#include <metal_stdlib>
using namespace metal;

struct ScanPoint { float4 positionSeed; float4 normal; };
struct ScanVertex { float4 position; float2 uv; float2 padding; };
struct ScanUniforms {
    float4 timing;       // elapsed, reduced motion, point count, unused
    float4 origin;       // entry eye position
    float4 eye;          // current eye position for billboards only
    float4 forward;      // entry gaze; reveal never chases the user's head
};

float scanHash(float3 p) { return fract(sin(dot(p, float3(127.1, 311.7, 74.7))) * 43758.5453); }
float revealRadius(float t) {
    // Give the blue reconstructed room a readable middle beat before opening
    // the forward field of view; sweep the unseen rear hemisphere last.
    return t <= 2.1f ? -0.16f + smoothstep(0.9f, 2.1f, t) * 1.12f
        : 0.96f + smoothstep(2.1f, 2.4f, t) * (M_PI_F + 0.14f - 0.96f);
}
float scanArrival(float3 direction, constant ScanUniforms &u) {
    float3 right = normalize(cross(u.forward.xyz, float3(0, 1, 0)) + float3(0.00001f, 0, 0));
    float yaw = atan2(dot(direction, right), dot(direction, u.forward.xyz));
    return (yaw / M_PI_F * 0.5f + 0.5f) * 0.9f;
}
float angleToGaze(float3 direction, constant ScanUniforms &u) {
    return acos(clamp(dot(direction, u.forward.xyz), -1.0f, 1.0f));
}

kernel void panoramaScanParticles(device const ScanPoint *points [[buffer(0)]],
                                  device ScanVertex *vertices [[buffer(1)]],
                                  constant ScanUniforms &u [[buffer(2)]],
                                  uint id [[thread_position_in_grid]]) {
    if (id >= uint(u.timing.z)) return;
    float t = u.timing.x, seed = points[id].positionSeed.w;
    float3 base = points[id].positionSeed.xyz;
    float3 relative = base - u.origin.xyz;
    float distance = max(0.01f, length(relative));
    float3 direction = relative / distance;
    float arrival = scanArrival(direction, u);
    float edge = clamp(points[id].normal.w, 0.0f, 1.0f);
    float birth = smoothstep(-0.015f, 0.08f, t - arrival);
    float release = smoothstep(0.75f, 1.6f, t);
    // Components have zero derivative along their own axis: a bounded curl-like flow.
    float3 q = base * 2.1f;
    float3 flow = float3(sin(q.y * 3.0f + t) - cos(q.z * 4.0f - t),
                        sin(q.z * 3.0f - t) - cos(q.x * 4.0f + t),
                        sin(q.x * 3.0f + t) - cos(q.y * 4.0f - t)) * 0.5f;
    float angle = angleToGaze(direction, u), radius = revealRadius(t);
    float band = exp(-pow((angle - radius) / 0.10f, 2.0f));
    float3 converge = u.forward.xyz - direction * dot(u.forward.xyz, direction);
    float3 spiral = cross(direction, u.forward.xyz);
    float3 position = base + release * (flow * (0.055f + seed * 0.09f)
                                      + points[id].normal.xyz * 0.025f
                                      + (converge * 0.16f + spiral * 0.10f) * band);
    float3 towardEye = normalize(u.eye.xyz - position + float3(0.00001f));
    float3 reference = abs(towardEye.y) > 0.95f ? float3(1,0,0) : float3(0,1,0);
    float3 right = normalize(cross(reference, towardEye));
    float3 up = normalize(cross(towardEye, right));
    float visible = birth * smoothstep(-0.015f, 0.065f, angle - radius)
                         * (1.0f - smoothstep(2.18f, 2.4f, t));
    if (t < 0 || u.timing.y > 0.5f) visible = 0;
    // Constant angular size: distant particles don't become large foreground flakes.
    float scanPulse = exp(-pow((t - arrival) / 0.055f, 2.0f));
    float size = min(0.006f, length(u.eye.xyz - position) * 0.00070f)
                 * (0.82f + seed * 0.18f + edge * 0.40f + scanPulse * 0.25f) * visible;
    float stretch = seed < 0.07f ? 1.0f + release * band * 3.0f : 1.0f;
    const float2 corners[4] = {float2(-1,-1), float2(1,-1), float2(1,1), float2(-1,1)};
    for (uint v = 0; v < 4; ++v) {
        float2 c = corners[v];
        vertices[id * 4 + v].position = float4(position + right * c.x * size * stretch + up * c.y * size, 1);
        vertices[id * 4 + v].uv = c * 0.5f + 0.5f;
        vertices[id * 4 + v].padding = 0;
    }
}

kernel void panoramaRevealMask(texture2d<float, access::write> mask [[texture(0)]],
                               texture2d<float, access::write> rim [[texture(1)]],
                               texture2d<float, access::write> atmosphere [[texture(2)]],
                               constant ScanUniforms &u [[buffer(0)]],
                               uint2 id [[thread_position_in_grid]]) {
    if (id.x >= mask.get_width() || id.y >= mask.get_height()) return;
    float2 uv = (float2(id) + 0.5f) / float2(mask.get_width(), mask.get_height());
    // Match InsideOutSphere's existing equirectangular UVs, including its Y direction.
    float theta = (1.0f - uv.y) * M_PI_F, phi = uv.x * 2.0f * M_PI_F;
    float3 direction = float3(cos(phi) * sin(theta), cos(theta), sin(phi) * sin(theta));
    float t = u.timing.x, alpha = 0, glow = 0;
    if (u.timing.y > 0.5f) {
        alpha = smoothstep(0.0f, 0.4f, t);
    } else if (t >= 2.4f) {
        alpha = 1;
    } else if (t > 0.9f) {
        float angle = angleToGaze(direction, u);
        // Direction-space noise is continuous across the longitude seam.
        float noise = (scanHash(floor(direction * 240.0f)) - 0.5f) * 0.015f;
        float delta = angle + noise - revealRadius(t);
        alpha = 1.0f - smoothstep(-0.009f, 0.009f, delta);
        glow = exp(-abs(delta) * 210.0f) * (0.35f + 0.4f * scanHash(floor(direction * 65.0f)));
        glow *= smoothstep(0.9f, 1.0f, t) * (1.0f - smoothstep(2.25f, 2.4f, t));
    }
    mask.write(float4(alpha), id);
    rim.write(float4(0.008f, 0.52f, 1.0f, glow), id);
    // Render our own temporary navy veil: preferredSurroundingsEffect is only
    // a system preference and cannot guarantee a dark reconstruction stage.
    // It is cut out by exactly the same reveal mask, leaving video colors intact.
    float scanned = smoothstep(-0.035f, 0.08f, t - scanArrival(direction, u));
    float veil = (t >= 0 && t < 2.4f && u.timing.y < 0.5f) ? scanned * 0.982f * (1 - alpha) : 0;
    float sweep = exp(-pow((t - scanArrival(direction, u)) / 0.018f, 2.0f));
    sweep *= 1 - smoothstep(0.84f, 0.94f, t);
    float3 navy = float3(0.0015f, 0.006f, 0.018f);
    atmosphere.write(float4(navy + float3(0.001f, 0.035f, 0.10f) * sweep, veil), id);
}
