using System;
using System.IO;
using UnityEditor;
using UnityEditor.SceneManagement;
using UnityEngine;
using UnityEngine.SceneManagement;
using VRC.SDKBase;

namespace RealtimeGI.Editor
{
    public static class GIOcclusionBaker
    {
        private const int NX = 32;
        private const int NY = 16;
        private const int NZ = 32;
        private const int TILE_X = 4;
        private const int TILE_Y = 4;
        private const int EW = 2;
        private const int OCC_W = NX * TILE_X; // 128
        private const int OCC_H = NZ * TILE_Y; // 128
        private const int RT_W = OCC_W * EW;   // 256
        private const int RT_H = OCC_H;        // 128

        public static Vector2Int VoxelToOccTexel(int x, int y, int z)
        {
            x = Mathf.Clamp(x, 0, NX - 1);
            y = Mathf.Clamp(y, 0, NY - 1);
            z = Mathf.Clamp(z, 0, NZ - 1);
            int tx = y % TILE_X;
            int ty = y / TILE_X;
            return new Vector2Int(tx * NX + x, ty * NZ + z);
        }

        public static Vector2Int VoxelToStoreTexel(int x, int y, int z, int elemX)
        {
            Vector2Int o = VoxelToOccTexel(x, y, z);
            return new Vector2Int(o.x * EW + elemX, o.y);
        }

        [MenuItem("RealtimeGI/Bake Static Occlusion From Scene")]
        public static Texture2D BakeFromActiveScene()
        {
            var manager = UnityEngine.Object.FindObjectOfType<RealtimeGIManager>();
            Vector3 volMin = manager != null ? manager.volumeMin : new Vector3(-16f, 0f, -16f);
            Vector3 volSize = manager != null ? manager.volumeSize : new Vector3(32f, 16f, 32f);
            Vector3 voxelSize = new Vector3(volSize.x / NX, volSize.y / NY, volSize.z / NZ);

            var tex = new Texture2D(OCC_W, OCC_H, TextureFormat.RGBA32, false, true);
            tex.filterMode = FilterMode.Point;
            tex.wrapMode = TextureWrapMode.Clamp;

            Color[] pixels = new Color[OCC_W * OCC_H];
            int solidCount = 0;

            for (int y = 0; y < NY; y++)
            {
                for (int z = 0; z < NZ; z++)
                {
                    for (int x = 0; x < NX; x++)
                    {
                        Vector3 center = volMin + new Vector3(
                            (x + 0.5f) * voxelSize.x,
                            (y + 0.5f) * voxelSize.y,
                            (z + 0.5f) * voxelSize.z
                        );

                        Collider[] hits = Physics.OverlapBox(center, voxelSize * 0.45f, Quaternion.identity);
                        bool blocked = hits != null && hits.Length > 0;
                        Vector2Int p = VoxelToOccTexel(x, y, z);
                        if (blocked)
                        {
                            Color albedo = new Color(0.75f, 0.75f, 0.75f, 1f);
                            int colorCount = 0;
                            Color sum = Color.black;
                            for (int h = 0; h < hits.Length; h++)
                            {
                                var rend = hits[h].GetComponent<Renderer>();
                                if (rend != null && rend.sharedMaterial != null && rend.sharedMaterial.HasProperty("_Color"))
                                {
                                    Color mc = rend.sharedMaterial.GetColor("_Color").linear;
                                    sum += mc;
                                    colorCount++;
                                }
                            }
                            if (colorCount > 0)
                            {
                                albedo = new Color(sum.r / colorCount, sum.g / colorCount, sum.b / colorCount, 1f);
                            }
                            pixels[p.y * OCC_W + p.x] = albedo;
                            solidCount++;
                        }
                        else
                        {
                            pixels[p.y * OCC_W + p.x] = new Color(0f, 0f, 0f, 0f);
                        }
                    }
                }
            }

            tex.SetPixels(pixels);
            tex.Apply();

            string assetPath = "Assets/RealtimeGI/StaticOcclusionMap.png";
            File.WriteAllBytes(assetPath, tex.EncodeToPNG());
            AssetDatabase.ImportAsset(assetPath, ImportAssetOptions.ForceUpdate);

            var importer = AssetImporter.GetAtPath(assetPath) as TextureImporter;
            if (importer != null)
            {
                importer.sRGBTexture = false;
                importer.filterMode = FilterMode.Point;
                importer.wrapMode = TextureWrapMode.Clamp;
                importer.mipmapEnabled = false;
                importer.textureCompression = TextureImporterCompression.Uncompressed;
                importer.npotScale = TextureImporterNPOTScale.None;
                importer.SaveAndReimport();
            }

            var savedTex = AssetDatabase.LoadAssetAtPath<Texture2D>(assetPath);
            if (manager != null)
            {
                manager.staticOcclusionMap = savedTex;
                EditorUtility.SetDirty(manager);
            }

            Debug.Log($"[RealtimeGI] Baked StaticOcclusionMap ({OCC_W}x{OCC_H}), solid voxels: {solidCount}/{NX * NY * NZ}");
            return savedTex;
        }

        [MenuItem("RealtimeGI/Run Automated Verification")]
        public static string RunAutomatedVerification()
        {
            Shader updateShader = Shader.Find("RealtimeGI/GIUpdate");
            Shader surfaceShader = Shader.Find("RealtimeGI/SurfaceLit");
            if (updateShader == null)
                throw new Exception("Shader 'RealtimeGI/GIUpdate' not found or failed to compile.");
            if (surfaceShader == null)
                throw new Exception("Shader 'RealtimeGI/SurfaceLit' not found or failed to compile.");
            if (!updateShader.isSupported)
                throw new Exception("Shader 'RealtimeGI/GIUpdate' is not supported on current GPU.");

            Material mat = new Material(updateShader);
            Texture2D occTex = new Texture2D(OCC_W, OCC_H, TextureFormat.RGBA32, false, true);
            occTex.filterMode = FilterMode.Point;
            occTex.wrapMode = TextureWrapMode.Clamp;

            // Build synthetic occlusion wall at x = 16 and x = 17 across all Y and Z
            Color[] occPixels = new Color[OCC_W * OCC_H];
            for (int y = 0; y < NY; y++)
            {
                for (int z = 0; z < NZ; z++)
                {
                    for (int x = 0; x < NX; x++)
                    {
                        bool isWall = (x == 16 || x == 17);
                        Vector2Int p = VoxelToOccTexel(x, y, z);
                        occPixels[p.y * OCC_W + p.x] = isWall ? new Color(0.8f, 0.8f, 0.8f, 1f) : new Color(0f, 0f, 0f, 0f);
                    }
                }
            }
            occTex.SetPixels(occPixels);
            occTex.Apply();

            RenderTexture rt0 = new RenderTexture(RT_W, RT_H, 0, RenderTextureFormat.ARGBHalf);
            rt0.filterMode = FilterMode.Point;
            rt0.wrapMode = TextureWrapMode.Clamp;
            rt0.Create();

            RenderTexture rt1 = new RenderTexture(RT_W, RT_H, 0, RenderTextureFormat.ARGBHalf);
            rt1.filterMode = FilterMode.Point;
            rt1.wrapMode = TextureWrapMode.Clamp;
            rt1.Create();

            Vector3 volMin = new Vector3(-16f, 0f, -16f);
            Vector3 volSize = new Vector3(32f, 16f, 32f);

            mat.SetTexture("_OccMap", occTex);
            mat.SetVector("_VolumeMin", new Vector4(volMin.x, volMin.y, volMin.z, 0f));
            mat.SetVector("_VolumeSize", new Vector4(volSize.x, volSize.y, volSize.z, 0f));
            mat.SetFloat("_Decay", 0.94f);
            mat.SetFloat("_BounceBoost", 1.15f);

            // Init pass via VRCGraphics.Blit
            mat.SetFloat("_Init", 1f);
            VRCGraphics.Blit(null, rt0, mat);
            VRCGraphics.Blit(null, rt1, mat);
            mat.SetFloat("_Init", 0f);

            // Place a red point light at voxel (12, 8, 16) -> world (-3.5, 8.5, 0.5)
            Vector4[] lightPos = new Vector4[8];
            Vector4[] lightCol = new Vector4[8];
            lightPos[0] = new Vector4(-3.5f, 8.5f, 0.5f, 12.0f);
            lightCol[0] = new Vector4(1.0f, 0.2f, 0.1f, 8.0f);

            mat.SetFloat("_LightCount", 1f);
            mat.SetVectorArray("_LightPosRange", lightPos);
            mat.SetVectorArray("_LightColorInt", lightCol);

            bool outputIs0 = true;
            const int steps = 24;
            for (int s = 0; s < steps; s++)
            {
                RenderTexture src = outputIs0 ? rt0 : rt1;
                RenderTexture dst = outputIs0 ? rt1 : rt0;
                mat.SetTexture("_Store", src);
                VRCGraphics.Blit(null, dst, mat);
                outputIs0 = !outputIs0;
            }

            RenderTexture finalRT = outputIs0 ? rt0 : rt1;

            // Read back to CPU for quantitative verification
            Texture2D readback = new Texture2D(RT_W, RT_H, TextureFormat.RGBAHalf, false, true);
            RenderTexture prevActive = RenderTexture.active;
            RenderTexture.active = finalRT;
            readback.ReadPixels(new Rect(0, 0, RT_W, RT_H), 0, 0);
            readback.Apply();
            RenderTexture.active = prevActive;

            Color SampleL0(int x, int y, int z)
            {
                Vector2Int p = VoxelToStoreTexel(x, y, z, 0);
                return readback.GetPixel(p.x, p.y);
            }

            Color SampleL1(int x, int y, int z)
            {
                Vector2Int p = VoxelToStoreTexel(x, y, z, 1);
                return readback.GetPixel(p.x, p.y);
            }

            Color srcL0 = SampleL0(12, 8, 16);
            Color leftL0 = SampleL0(9, 8, 16);
            Color leftL1 = SampleL1(9, 8, 16);
            Color rightNearL0 = SampleL0(14, 8, 16);
            Color rightNearL1 = SampleL1(14, 8, 16);
            Color wallL0 = SampleL0(16, 8, 16);
            Color behindWallL0 = SampleL0(19, 8, 16);

            int nanInfCount = 0;
            float maxVal = 0f;
            Color[] all = readback.GetPixels();
            for (int i = 0; i < all.Length; i++)
            {
                Color c = all[i];
                if (float.IsNaN(c.r) || float.IsNaN(c.g) || float.IsNaN(c.b) ||
                    float.IsInfinity(c.r) || float.IsInfinity(c.g) || float.IsInfinity(c.b))
                {
                    nanInfCount++;
                }
                else
                {
                    maxVal = Mathf.Max(maxVal, Mathf.Abs(c.r), Mathf.Abs(c.g), Mathf.Abs(c.b));
                }
            }

            // Cleanup
            rt0.Release();
            rt1.Release();
            UnityEngine.Object.DestroyImmediate(rt0);
            UnityEngine.Object.DestroyImmediate(rt1);
            UnityEngine.Object.DestroyImmediate(occTex);
            UnityEngine.Object.DestroyImmediate(readback);
            UnityEngine.Object.DestroyImmediate(mat);

            bool passInject = srcL0.r > 0.5f && srcL0.r > srcL0.b * 3.0f;
            bool passPropagate = leftL0.r > 0.005f && rightNearL0.r > 0.02f;
            bool passDirection = leftL1.r < -0.0005f && rightNearL1.r > 0.001f;
            bool passOcclusion = wallL0.r < 0.0001f && behindWallL0.r < 0.0001f;
            bool passStability = nanInfCount == 0 && maxVal <= 64.01f;
            bool allPass = passInject && passPropagate && passDirection && passOcclusion && passStability;

            string report =
                $"ALL_PASS={allPass}\n" +
                $"1_INJECT={passInject} (srcL0={srcL0.r:F4},{srcL0.g:F4},{srcL0.b:F4})\n" +
                $"2_PROPAGATE={passPropagate} (left3L0.r={leftL0.r:F5}, right2L0.r={rightNearL0.r:F5})\n" +
                $"3_DIRECTION={passDirection} (left3L1.x={leftL1.r:F5} [<0], right2L1.x={rightNearL1.r:F5} [>0])\n" +
                $"4_OCCLUSION={passOcclusion} (wallL0.r={wallL0.r:F6}, behindWallL0.r={behindWallL0.r:F6})\n" +
                $"5_STABILITY={passStability} (nanInf={nanInfCount}, maxAbs={maxVal:F4})";

            Debug.Log("[RealtimeGI Verification]\n" + report);
            return report;
        }

        [MenuItem("RealtimeGI/Create Demo Test Scene")]
        public static void CreateDemoScene()
        {
            Scene scene = EditorSceneManager.NewScene(NewSceneSetup.DefaultGameObjects, NewSceneMode.Single);

            Shader surfaceShader = Shader.Find("RealtimeGI/SurfaceLit");
            Shader updateShader = Shader.Find("RealtimeGI/GIUpdate");

            Material roomMat = new Material(surfaceShader);
            roomMat.SetColor("_Color", new Color(0.85f, 0.85f, 0.85f, 1f));
            AssetDatabase.CreateAsset(roomMat, "Assets/RealtimeGI/GI_RoomSurface.mat");

            Material updateMat = new Material(updateShader);
            AssetDatabase.CreateAsset(updateMat, "Assets/RealtimeGI/GI_UpdateMat.mat");

            // Floor & divider wall
            GameObject floor = GameObject.CreatePrimitive(PrimitiveType.Cube);
            floor.name = "GI_Floor";
            floor.transform.position = new Vector3(0f, -0.5f, 0f);
            floor.transform.localScale = new Vector3(24f, 1f, 24f);
            floor.GetComponent<Renderer>().sharedMaterial = roomMat;

            GameObject wall = GameObject.CreatePrimitive(PrimitiveType.Cube);
            wall.name = "GI_DividerWall";
            wall.transform.position = new Vector3(0.5f, 4f, 0f);
            wall.transform.localScale = new Vector3(2f, 8f, 18f);
            wall.GetComponent<Renderer>().sharedMaterial = roomMat;

            // Dynamic Point Light
            GameObject lightGo = new GameObject("GI_DynamicRedLight");
            Light pt = lightGo.AddComponent<Light>();
            pt.type = LightType.Point;
            pt.color = new Color(1f, 0.25f, 0.15f);
            pt.intensity = 6f;
            pt.range = 14f;
            lightGo.transform.position = new Vector3(-4f, 3f, 0f);

            // Manager GameObject
            GameObject mgrGo = new GameObject("RealtimeGIManager");
            var mgr = mgrGo.AddComponent<RealtimeGIManager>();
            mgr.giUpdateMat = updateMat;
            mgr.dynamicLights = new Light[] { pt };

            Physics.SyncTransforms();
            BakeFromActiveScene();

            string scenePath = "Assets/RealtimeGI/RealtimeGI_TestScene.unity";
            EditorSceneManager.SaveScene(scene, scenePath);
            AssetDatabase.SaveAssets();
            Debug.Log("[RealtimeGI] Created demo scene at " + scenePath);
        }
    }
}
