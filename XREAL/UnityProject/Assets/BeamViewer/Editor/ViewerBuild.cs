using System;
using System.IO;
using BeamViewer;
using UnityEditor;
using UnityEditor.Build;
using UnityEditor.Build.Reporting;
using UnityEditor.SceneManagement;
using UnityEngine;
using UnityEngine.Rendering;
using Unity.XR.XREAL;

public static class ViewerBuild
{
    const string ScenePath = "Assets/BeamViewer/Scenes/BeamPanorama.unity";
    const string RigPath = "Packages/com.xreal.xr/Runtime/Prefabs/XR Interaction Hands Setup.prefab";

    [MenuItem("Beam Viewer/1 - Generate panorama scene")]
    public static void CreateScene()
    {
        if (!Application.isBatchMode && !EditorSceneManager.SaveCurrentModifiedScenesIfUserWantsTo()) return;
        var rig = AssetDatabase.LoadAssetAtPath<GameObject>(RigPath);
        if (!rig) throw new BuildFailedException("XREAL rig missing. Resolve SDK packages first.");
        var texture = AssetDatabase.LoadAssetAtPath<Texture2D>("Assets/BeamViewer/Calibration/calibration.png");
        if (!texture) throw new BuildFailedException("Calibration texture missing");
        var importer = (TextureImporter)AssetImporter.GetAtPath(AssetDatabase.GetAssetPath(texture));
        importer.wrapModeU = TextureWrapMode.Repeat;
        importer.wrapModeV = TextureWrapMode.Clamp;
        importer.mipmapEnabled = false;
        importer.SaveAndReimport();
        var scene = EditorSceneManager.NewScene(NewSceneSetup.EmptyScene, NewSceneMode.Single);
        var instance = (GameObject)PrefabUtility.InstantiatePrefab(rig);
        instance.name = "XREAL viewing rig";
        instance.transform.SetPositionAndRotation(Vector3.zero, Quaternion.identity);
        foreach (var camera in instance.GetComponentsInChildren<Camera>(true))
        {
            camera.clearFlags = CameraClearFlags.Skybox;
            camera.rect = new Rect(0, 0, 1, 1);
            // Use the SDK's actual projection matrix/FOV. Desktop preview FOV is not copied here.
        }
        string folder = "Assets/BeamViewer/Scenes";
        Directory.CreateDirectory(folder);
        var shader = Shader.Find("BeamViewer/MonoPanorama");
        if (!shader) throw new BuildFailedException("Panoramic skybox shader missing");
        string materialPath = folder + "/Panorama.mat";
        var mat = AssetDatabase.LoadAssetAtPath<Material>(materialPath);
        if (!mat) { mat = new Material(shader); AssetDatabase.CreateAsset(mat, materialPath); }
        mat.SetTexture("_MainTex", texture);
        mat.SetFloat("_Exposure", 1);
        var viewer = new GameObject("Beam panorama viewer").AddComponent<PanoramaViewer>();
        viewer.panoramaMaterial = mat;
        viewer.calibrationTexture = texture;
        RenderSettings.skybox = mat;
        RenderSettings.fog = false;
        EditorSceneManager.SaveScene(scene, ScenePath);
        EditorBuildSettings.scenes = new[] { new EditorBuildSettingsScene(ScenePath, true) };
        var settings = XREALSettings.GetSettings();
        if (!settings) throw new BuildFailedException("XREAL settings asset missing");
        settings.InitialTrackingType = TrackingType.MODE_3DOF;
        EditorUtility.SetDirty(settings);
        AssetDatabase.SaveAssets();
        Debug.Log("[BeamViewer] Generated panorama scene using official XREAL rig");
    }

    [MenuItem("Beam Viewer/2 - Build Android APK")]
    public static void BuildAndroid()
    {
        if (!File.Exists("Assets/Plugins/Android/arm64-v8a/libbeamdecoder.so"))
            throw new BuildFailedException("Native decoder missing. Run tools/build_native.py before building.");
        if (EditorUserBuildSettings.activeBuildTarget != BuildTarget.Android &&
            !EditorUserBuildSettings.SwitchActiveBuildTarget(BuildTargetGroup.Android, BuildTarget.Android))
            throw new BuildFailedException("Cannot switch to Android");
        CreateScene();
        PlayerSettings.companyName = "TSJY";
        PlayerSettings.productName = "拼装同看";
        PlayerSettings.SetApplicationIdentifier(NamedBuildTarget.Android, "com.tsjy.beamshared");
        PlayerSettings.bundleVersion = "0.3.3";
        PlayerSettings.colorSpace = ColorSpace.Gamma;
        PlayerSettings.Android.bundleVersionCode = 9;
        PlayerSettings.Android.minSdkVersion = AndroidSdkVersions.AndroidApiLevel29;
        PlayerSettings.Android.targetSdkVersion = AndroidSdkVersions.AndroidApiLevel34;
        PlayerSettings.defaultInterfaceOrientation = UIOrientation.Portrait;
        PlayerSettings.runInBackground = true;
        PlayerSettings.Android.targetArchitectures = AndroidArchitecture.ARM64;
        PlayerSettings.SetScriptingBackend(NamedBuildTarget.Android, ScriptingImplementation.IL2CPP);
        PlayerSettings.SetUseDefaultGraphicsAPIs(BuildTarget.Android, false);
        PlayerSettings.SetGraphicsAPIs(BuildTarget.Android, new[] { GraphicsDeviceType.OpenGLES3 });
        PlayerSettings.Android.forceInternetPermission = true;
        PlayerSettings.stripEngineCode = false;
        // Probing uses reflection-based JsonUtility DTOs; preserve them explicitly in link.xml too.
        Directory.CreateDirectory("Builds");
        var report = BuildPipeline.BuildPlayer(new BuildPlayerOptions {
            scenes = new[] { ScenePath }, target = BuildTarget.Android,
            // The SDK enables per-frame native trace in Development builds.
            // Keep application diagnostics and the existing development signing key,
            // without the high-volume trace that interferes with real-time playback.
            locationPathName = "Builds/BeamSharedView-0.3.3.apk", options = BuildOptions.None
        });
        if (report.summary.result != BuildResult.Succeeded)
            throw new BuildFailedException("APK build did not succeed: " + report.summary.result);
    }
}
