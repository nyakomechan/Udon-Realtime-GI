using UdonSharp;
using UnityEngine;
using VRC.SDKBase;

namespace RealtimeGI
{
    [UdonBehaviourSyncMode(BehaviourSyncMode.None)]
    public class RealtimeGIManager : UdonSharpBehaviour
    {
        [Header("Materials & Maps")]
        public Material giUpdateMat;
        public Texture2D staticOcclusionMap;

        [Header("GI Volume Bounds")]
        public Vector3 volumeMin = new Vector3(-16f, 0f, -16f);
        public Vector3 volumeSize = new Vector3(32f, 16f, 32f);

        [Header("Propagation Settings")]
        [Range(0.5f, 0.99f)] public float decay = 0.94f;
        [Range(0.5f, 2.0f)] public float bounceBoost = 1.15f;
        [Range(1, 4)] public int stepsPerUpdate = 1;
        [Range(1, 4)] public int updateIntervalFrames = 1;

        [Header("Dynamic Point Lights (Max 8)")]
        public Light[] dynamicLights;

        // 32x16x32 grid * 2x1 pixel packing = 256x128
        private const int RT_W = 256;
        private const int RT_H = 128;
        private const int MAX_LIGHTS = 8;

        private RenderTexture _rt0;
        private RenderTexture _rt1;
        private bool _outputIs0 = true;
        private bool _initialized = false;
        private int _frameCounter = 0;

        private int _idUdonGIStore;
        private int _idUdonGIMin;
        private int _idUdonGIInvSize;

        private Vector4[] _lightPosRange;
        private Vector4[] _lightColorInt;

        private void Start()
        {
            InitializeGI();
        }

        public void InitializeGI()
        {
            if (_initialized || giUpdateMat == null) return;

            // depth = 0 for Meta Quest compatibility with VRCGraphics.Blit
            _rt0 = new RenderTexture(RT_W, RT_H, 0, RenderTextureFormat.ARGBHalf);
            _rt0.filterMode = FilterMode.Point;
            _rt0.wrapMode = TextureWrapMode.Clamp;
            _rt0.Create();

            _rt1 = new RenderTexture(RT_W, RT_H, 0, RenderTextureFormat.ARGBHalf);
            _rt1.filterMode = FilterMode.Point;
            _rt1.wrapMode = TextureWrapMode.Clamp;
            _rt1.Create();

            _lightPosRange = new Vector4[MAX_LIGHTS];
            _lightColorInt = new Vector4[MAX_LIGHTS];

            _idUdonGIStore = VRCShader.PropertyToID("_UdonGI_Store");
            _idUdonGIMin = VRCShader.PropertyToID("_UdonGI_Min");
            _idUdonGIInvSize = VRCShader.PropertyToID("_UdonGI_InvSize");

            if (staticOcclusionMap != null)
            {
                giUpdateMat.SetTexture("_OccMap", staticOcclusionMap);
            }

            giUpdateMat.SetVector("_VolumeMin", new Vector4(volumeMin.x, volumeMin.y, volumeMin.z, 0f));
            giUpdateMat.SetVector("_VolumeSize", new Vector4(volumeSize.x, volumeSize.y, volumeSize.z, 0f));

            VRCShader.SetGlobalVector(_idUdonGIMin, new Vector4(volumeMin.x, volumeMin.y, volumeMin.z, 0f));
            VRCShader.SetGlobalVector(_idUdonGIInvSize, new Vector4(
                1f / Mathf.Max(volumeSize.x, 0.001f),
                1f / Mathf.Max(volumeSize.y, 0.001f),
                1f / Mathf.Max(volumeSize.z, 0.001f),
                0f
            ));

            // Clear both ping-pong buffers via Init pass
            giUpdateMat.SetFloat("_Init", 1f);
            VRCGraphics.Blit(null, _rt0, giUpdateMat);
            VRCGraphics.Blit(null, _rt1, giUpdateMat);
            giUpdateMat.SetFloat("_Init", 0f);

            VRCShader.SetGlobalTexture(_idUdonGIStore, _rt0);
            _outputIs0 = true;
            _initialized = true;
        }

        private void Update()
        {
            if (!_initialized) return;

            _frameCounter++;
            if (_frameCounter < updateIntervalFrames) return;
            _frameCounter = 0;

            StepGI();
        }

        public void StepGI()
        {
            if (!_initialized || giUpdateMat == null) return;

            int count = 0;
            if (dynamicLights != null)
            {
                int len = dynamicLights.Length;
                for (int i = 0; i < len && count < MAX_LIGHTS; i++)
                {
                    Light l = dynamicLights[i];
                    if (l == null || !l.enabled || !l.gameObject.activeInHierarchy) continue;

                    Vector3 p = l.transform.position;
                    Color c = l.color.linear;
                    _lightPosRange[count] = new Vector4(p.x, p.y, p.z, l.range);
                    _lightColorInt[count] = new Vector4(c.r, c.g, c.b, l.intensity);
                    count++;
                }
            }

            giUpdateMat.SetFloat("_LightCount", count);
            giUpdateMat.SetVectorArray("_LightPosRange", _lightPosRange);
            giUpdateMat.SetVectorArray("_LightColorInt", _lightColorInt);
            giUpdateMat.SetFloat("_Decay", decay);
            giUpdateMat.SetFloat("_BounceBoost", bounceBoost);

            for (int s = 0; s < stepsPerUpdate; s++)
            {
                RenderTexture src = _outputIs0 ? _rt0 : _rt1;
                RenderTexture dst = _outputIs0 ? _rt1 : _rt0;

                giUpdateMat.SetTexture("_Store", src);
                VRCGraphics.Blit(null, dst, giUpdateMat);
                VRCShader.SetGlobalTexture(_idUdonGIStore, dst);
                _outputIs0 = !_outputIs0;
            }
        }

        public RenderTexture GetCurrentRT()
        {
            return _outputIs0 ? _rt0 : _rt1;
        }
    }
}
