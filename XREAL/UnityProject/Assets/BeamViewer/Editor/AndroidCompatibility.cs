#if UNITY_ANDROID
using System.IO;
using System.Text.RegularExpressions;
using UnityEditor.Android;
using UnityEngine;

// XREAL 3.1 ships nr_loader and nr_common with the same nrsdk.pack namespace.
// AGP 9 changed this check from a warning to an error. Use its supported compatibility option.
public sealed class AndroidCompatibility : IPostGenerateGradleAndroidProject
{
    public int callbackOrder => 10000;
    public void OnPostGenerateGradleAndroidProject(string path)
    {
        string root = Path.GetDirectoryName(path.TrimEnd(Path.DirectorySeparatorChar));
        string properties = Path.Combine(root, "gradle.properties");
        string contents = File.Exists(properties) ? File.ReadAllText(properties) : "";
        const string setting = "android.uniquePackageNames=false";
        if (Regex.IsMatch(contents, @"(?m)^android\.uniquePackageNames=.*$"))
            contents = Regex.Replace(contents, @"(?m)^android\.uniquePackageNames=.*$", setting);
        else contents += "\n# Compatibility for XREAL SDK 3.1 library namespaces\n" + setting + "\n";
        File.WriteAllText(properties, contents);
        Debug.Log("[BeamViewer] Enabled AGP vendor namespace compatibility");
    }
}
#endif
