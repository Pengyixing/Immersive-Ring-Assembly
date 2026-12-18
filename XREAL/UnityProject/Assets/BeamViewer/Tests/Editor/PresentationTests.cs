using NUnit.Framework;
using UnityEditor;
using UnityEngine;

public sealed class PresentationTests
{
    [Test]
    public void ChineseUiFontContainsMainLabels()
    {
        var font=Resources.Load<Font>("BeamViewer/NotoSansSC");
        Assert.IsNotNull(font);
        foreach(char character in "全景观看连接设置视角归中只读实时演示")
            Assert.IsTrue(font.HasCharacter(character),"Missing glyph: "+character);
    }

    [TestCase(30, 0, "green")]
    [TestCase(120, 0, "orange")]
    [TestCase(210, 0, "purple")]
    [TestCase(300, 0, "blue")]
    [TestCase(30, 90, "orange")]
    [TestCase(120, 90, "purple")]
    [TestCase(30, -90, "blue")]
    public void PanoramaShaderSamplesDifferentDirections(float yaw,float alignment,string expected)
    {
        var shader=Shader.Find("BeamViewer/MonoPanorama");
        Assert.IsNotNull(shader);
        Assert.IsFalse(ShaderUtil.ShaderHasError(shader));
        var chart=AssetDatabase.LoadAssetAtPath<Texture2D>("Assets/BeamViewer/Calibration/calibration.png");
        Assert.IsNotNull(chart);
        var material=new Material(shader);material.SetTexture("_MainTex",chart);material.SetFloat("_Exposure",1);
        if(alignment!=0)
            material.SetMatrix("_BeamBasis",Matrix4x4.Rotate(Quaternion.AngleAxis(alignment,Vector3.up)));
        var previous=RenderSettings.skybox;var previousActive=RenderTexture.active;
        var cameraObject=new GameObject("Panorama projection test");
        var target=new RenderTexture(64,64,24);
        var sampled=new Texture2D(64,64,TextureFormat.RGB24,false);
        try
        {
            RenderSettings.skybox=material;
            var camera=cameraObject.AddComponent<Camera>();
            camera.stereoTargetEye=StereoTargetEyeMask.None;
            camera.clearFlags=CameraClearFlags.Skybox;camera.cullingMask=0;
            camera.fieldOfView=60;camera.transform.rotation=Quaternion.Euler(-20,yaw,0);
            camera.targetTexture=target;target.Create();camera.Render();
            RenderTexture.active=target;sampled.ReadPixels(new Rect(0,0,64,64),0,0);sampled.Apply();
            Color pixel=sampled.GetPixel(32,32);
            bool correct=expected=="green"?pixel.g>pixel.r*1.5f && pixel.g>pixel.b*1.2f:
                expected=="orange"?pixel.r>pixel.g*1.2f && pixel.g>pixel.b*1.2f:
                expected=="purple"?pixel.b>pixel.r*1.2f && pixel.r>pixel.g*1.2f:
                pixel.b>pixel.g && pixel.g>pixel.r*1.5f;
            Assert.IsTrue(correct,"Unexpected panorama direction color: "+pixel+" expected "+expected);
        }
        finally
        {
            RenderTexture.active=previousActive;RenderSettings.skybox=previous;
            Object.DestroyImmediate(cameraObject);target.Release();Object.DestroyImmediate(target);
            Object.DestroyImmediate(sampled);Object.DestroyImmediate(material);
        }
    }
}
