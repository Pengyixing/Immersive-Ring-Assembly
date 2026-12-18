#include <jni.h>
#include <GLES3/gl3.h>
#include <GLES2/gl2ext.h>
#include <android/log.h>
#include <atomic>
#include <memory>
#include <mutex>
#include <unordered_map>

namespace {
std::atomic<JavaVM*> vm{nullptr};
std::mutex contextsMutex;
int nextId = 1;
struct Context {
    jobject bridge = nullptr;
    jfloatArray matrix = nullptr;
    jmethodID created = nullptr, update = nullptr, release = nullptr;
    int width = 0, height = 0;
    GLuint external = 0, framebuffer = 0, program = 0, vao = 0;
    std::atomic<GLuint> texture{0};
    std::atomic<int> error{0};
};
std::unordered_map<int, std::shared_ptr<Context>> contexts;
JNIEnv* environment() {
    JNIEnv* env = nullptr;
    auto* machine=vm.load();
    if (!machine) return nullptr;
    if (machine->GetEnv(reinterpret_cast<void**>(&env), JNI_VERSION_1_6) != JNI_OK)
        if (machine->AttachCurrentThread(&env, nullptr) != JNI_OK) return nullptr;
    return env;
}
std::shared_ptr<Context> find(int id) {
    std::lock_guard<std::mutex> guard(contextsMutex);
    const auto it = contexts.find(id);
    return it == contexts.end() ? nullptr : it->second;
}
bool exception(JNIEnv* env) {
    if (!env->ExceptionCheck()) return false;
    env->ExceptionClear();
    __android_log_print(ANDROID_LOG_ERROR, "BeamDecoder", "Java surface bridge failed");
    return true;
}

// Restore Unity's GL state after blitting; never draw through its bound VAO/FBO.
struct State {
    GLint draw, read, viewport[4], program, vao, active, texture2D, external, sampler;
    GLboolean blend, depth, cull, scissor, colorMask[4];
    State() {
        glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &draw);
        glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &read);
        glGetIntegerv(GL_VIEWPORT, viewport);
        glGetIntegerv(GL_CURRENT_PROGRAM, &program);
        glGetIntegerv(GL_VERTEX_ARRAY_BINDING, &vao);
        glGetIntegerv(GL_ACTIVE_TEXTURE, &active);
        glActiveTexture(GL_TEXTURE0);
        glGetIntegerv(GL_TEXTURE_BINDING_2D, &texture2D);
        glGetIntegerv(GL_TEXTURE_BINDING_EXTERNAL_OES, &external);
        glGetIntegerv(GL_SAMPLER_BINDING, &sampler);
        blend = glIsEnabled(GL_BLEND); depth = glIsEnabled(GL_DEPTH_TEST);
        cull = glIsEnabled(GL_CULL_FACE); scissor = glIsEnabled(GL_SCISSOR_TEST);
        glGetBooleanv(GL_COLOR_WRITEMASK, colorMask);
    }
    ~State() {
        glBindFramebuffer(GL_DRAW_FRAMEBUFFER, draw);
        glBindFramebuffer(GL_READ_FRAMEBUFFER, read);
        glViewport(viewport[0],viewport[1],viewport[2],viewport[3]);
        glUseProgram(program); glBindVertexArray(vao);
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, texture2D);
        glBindTexture(GL_TEXTURE_EXTERNAL_OES, external);
        glBindSampler(0, sampler); glActiveTexture(active);
        (blend ? glEnable : glDisable)(GL_BLEND);
        (depth ? glEnable : glDisable)(GL_DEPTH_TEST);
        (cull ? glEnable : glDisable)(GL_CULL_FACE);
        (scissor ? glEnable : glDisable)(GL_SCISSOR_TEST);
        glColorMask(colorMask[0],colorMask[1],colorMask[2],colorMask[3]);
    }
};

GLuint shader(GLenum type, const char* source) {
    GLuint s = glCreateShader(type);
    glShaderSource(s,1,&source,nullptr); glCompileShader(s);
    GLint ok = 0; glGetShaderiv(s,GL_COMPILE_STATUS,&ok);
    if (!ok) { glDeleteShader(s); return 0; }
    return s;
}
bool initialize(Context& c, JNIEnv* env) {
    State state;
    const char* vertex = R"(#version 300 es
        out vec2 uv;
        void main() {
            vec2 p = vec2(float((gl_VertexID << 1) & 2),float(gl_VertexID & 2));
            uv=p; gl_Position=vec4(p*2.0-1.0,0.0,1.0);
        })";
    const char* fragment = R"(#version 300 es
        #extension GL_OES_EGL_image_external_essl3 : require
        precision highp float;
        uniform samplerExternalOES source;
        uniform mat4 transform;
        in vec2 uv;
        out vec4 color;
        void main() { color=texture(source,(transform*vec4(uv,0.0,1.0)).xy); }
        )";
    GLuint vs = shader(GL_VERTEX_SHADER,vertex), fs = shader(GL_FRAGMENT_SHADER,fragment);
    if (!vs || !fs) {
        if(vs) glDeleteShader(vs);
        if(fs) glDeleteShader(fs);
        return false;
    }
    c.program=glCreateProgram(); glAttachShader(c.program,vs); glAttachShader(c.program,fs);
    glLinkProgram(c.program); glDeleteShader(vs); glDeleteShader(fs);
    GLint linked=0; glGetProgramiv(c.program,GL_LINK_STATUS,&linked);
    if (!linked) return false;
    glGenTextures(1,&c.external); glBindTexture(GL_TEXTURE_EXTERNAL_OES,c.external);
    glTexParameteri(GL_TEXTURE_EXTERNAL_OES,GL_TEXTURE_MIN_FILTER,GL_LINEAR);
    glTexParameteri(GL_TEXTURE_EXTERNAL_OES,GL_TEXTURE_MAG_FILTER,GL_LINEAR);
    glTexParameteri(GL_TEXTURE_EXTERNAL_OES,GL_TEXTURE_WRAP_S,GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_EXTERNAL_OES,GL_TEXTURE_WRAP_T,GL_CLAMP_TO_EDGE);
    GLuint texture=0; glGenTextures(1,&texture); glBindTexture(GL_TEXTURE_2D,texture);
    glTexImage2D(GL_TEXTURE_2D,0,GL_RGBA8,c.width,c.height,0,GL_RGBA,GL_UNSIGNED_BYTE,nullptr);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_WRAP_S,GL_REPEAT);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_WRAP_T,GL_CLAMP_TO_EDGE);
    c.texture.store(texture);
    glGenFramebuffers(1,&c.framebuffer); glBindFramebuffer(GL_FRAMEBUFFER,c.framebuffer);
    glFramebufferTexture2D(GL_FRAMEBUFFER,GL_COLOR_ATTACHMENT0,GL_TEXTURE_2D,texture,0);
    if (glCheckFramebufferStatus(GL_FRAMEBUFFER)!=GL_FRAMEBUFFER_COMPLETE) return false;
    glGenVertexArrays(1,&c.vao);
    env->CallVoidMethod(c.bridge,c.created,static_cast<jint>(c.external));
    return !exception(env);
}
void update(Context& c, JNIEnv* env) {
    if (c.error.load() || !c.texture.load()) return;
    State state;
    glActiveTexture(GL_TEXTURE0); glBindTexture(GL_TEXTURE_EXTERNAL_OES,c.external);
    const jboolean available=env->CallBooleanMethod(c.bridge,c.update,c.matrix);
    if (exception(env)) { c.error.store(2); return; }
    if (!available) return;
    float transform[16]; env->GetFloatArrayRegion(c.matrix,0,16,transform);
    glBindFramebuffer(GL_FRAMEBUFFER,c.framebuffer); glViewport(0,0,c.width,c.height);
    glDisable(GL_BLEND); glDisable(GL_DEPTH_TEST); glDisable(GL_CULL_FACE); glDisable(GL_SCISSOR_TEST);
    glColorMask(GL_TRUE,GL_TRUE,GL_TRUE,GL_TRUE); glBindSampler(0,0);
    glUseProgram(c.program); glBindVertexArray(c.vao);
    glUniform1i(glGetUniformLocation(c.program,"source"),0);
    glUniformMatrix4fv(glGetUniformLocation(c.program,"transform"),1,GL_FALSE,transform);
    glDrawArrays(GL_TRIANGLES,0,3);
}
void destroy(Context& c, JNIEnv* env) {
    env->CallVoidMethod(c.bridge,c.release); exception(env);
    GLuint texture=c.texture.exchange(0);
    if(texture) glDeleteTextures(1,&texture);
    if(c.external) glDeleteTextures(1,&c.external);
    if(c.framebuffer) glDeleteFramebuffers(1,&c.framebuffer);
    if(c.vao) glDeleteVertexArrays(1,&c.vao);
    if(c.program) glDeleteProgram(c.program);
    env->DeleteGlobalRef(c.bridge); env->DeleteGlobalRef(c.matrix);
}
void renderEvent(int event) {
    const int id=event>>2, operation=event&3;
    auto c=find(id); JNIEnv* env=environment();
    if(!c || !env) return;
    if(operation==0) { if(!initialize(*c,env)) c->error.store(1); }
    else if(operation==1) update(*c,env);
    else if(operation==2) {
        destroy(*c,env);
        std::lock_guard<std::mutex> guard(contextsMutex); contexts.erase(id);
    }
}
} // namespace

extern "C" JNIEXPORT jint JNICALL
Java_com_tsjy_beamviewer_DecoderBridge_nativeRegister(JNIEnv* env,jclass,jobject bridge,jint width,jint height) {
    JavaVM* machine=nullptr; env->GetJavaVM(&machine); vm.store(machine);
    auto c=std::make_shared<Context>(); c->width=width; c->height=height;
    c->bridge=env->NewGlobalRef(bridge);
    auto matrix=env->NewFloatArray(16); c->matrix=static_cast<jfloatArray>(env->NewGlobalRef(matrix));
    env->DeleteLocalRef(matrix);
    jclass type=env->GetObjectClass(bridge);
    c->created=env->GetMethodID(type,"onTextureCreated","(I)V");
    c->update=env->GetMethodID(type,"updateFrame","([F)Z");
    c->release=env->GetMethodID(type,"releaseSurface","()V");
    env->DeleteLocalRef(type);
    if(exception(env) || !c->created || !c->update || !c->release) {
        env->DeleteGlobalRef(c->bridge); env->DeleteGlobalRef(c->matrix); return 0;
    }
    std::lock_guard<std::mutex> guard(contextsMutex);
    const int id=nextId++; contexts[id]=c; return id;
}

extern "C" __attribute__((visibility("default"))) void* GetBeamRenderEventFunc() {
    return reinterpret_cast<void*>(&renderEvent);
}
extern "C" __attribute__((visibility("default"))) int GetBeamTextureId(int id) {
    auto c=find(id); return c?static_cast<int>(c->texture.load()):0;
}
extern "C" __attribute__((visibility("default"))) int GetBeamDecoderError(int id) {
    auto c=find(id); return c?c->error.load():3;
}
