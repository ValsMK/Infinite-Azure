using UnityEngine;
using UnityEngine.InputSystem;
using UnityEngine.Rendering;

namespace InfiniteAzure.Sky
{
    // One fixed canvas: input and the shader use the same normalized frame,
    // with (0, 0) in the lower left. Radii are fractions of the short side.
    [DisallowMultipleComponent, RequireComponent(typeof(Camera), typeof(Skybox))]
    public sealed class SkyCanvas : MonoBehaviour
    {
        [SerializeField] private Shader skyShader;
        [SerializeField] private Vector2 initialSun = new Vector2(0.69f, 0.68f);
        [SerializeField, Range(0.015f, 0.095f)] private float sunRadius = 0.043f;

        // An optional one-shot study, separate from the editable sun position.
        private const float WindDuration = 20f;
        private static readonly Vector2 WindSun = new Vector2(0.875f, 0.235f);
        private static readonly int WindTimeId = Shader.PropertyToID("_WindTime");
        private static readonly int SunId = Shader.PropertyToID("_Sun");
        private static readonly int NoiseId = Shader.PropertyToID("_CloudNoise");
        private RenderTexture noiseVolume;
        private Skybox skybox;
        private Material sky;
        private Material previousSky;
        private Vector2 sun;
        private Vector2 dragOffset;
        private Vector2 savedSun;
        private float windTime = -1f; // Negative means the still canvas.
        private bool windPaused;
        private bool dragging;
        private bool showHint;
        private float hideHintAt;
        private GUIStyle hint;

        private void OnEnable()
        {
            if (skyShader == null || !skyShader.isSupported)
            {
                Debug.LogError("Sky Canvas needs a supported sky shader.", this);
                enabled = false;
                return;
            }

            if (!BakeNoise())
                Debug.LogWarning("3D cloud texture unavailable; rendering the clear sky only.", this);

            skybox = GetComponent<Skybox>();
            previousSky = skybox.material;
            sky = new Material(skyShader) { hideFlags = HideFlags.HideAndDontSave };
            if (noiseVolume != null)
                sky.SetTexture(NoiseId, noiseVolume);
            skybox.material = sky;
            ResetSun();
            ShowHint(10f);
        }

        private bool BakeNoise()
        {
            if (!SystemInfo.supportsComputeShaders || !SystemInfo.supports3DTextures ||
                !SystemInfo.SupportsRandomWriteOnRenderTextureFormat(RenderTextureFormat.ARGB32))
                return false;

            var bake = Resources.Load<ComputeShader>("InfiniteAzureNoise");
            if (bake == null || !bake.HasKernel("Bake"))
                return false;

            const int size = 128;
            noiseVolume = new RenderTexture(size, size, 0, RenderTextureFormat.ARGB32,
                RenderTextureReadWrite.Linear)
            {
                name = "Cloud noise",
                hideFlags = HideFlags.HideAndDontSave,
                dimension = TextureDimension.Tex3D,
                volumeDepth = size,
                wrapMode = TextureWrapMode.Repeat,
                filterMode = FilterMode.Bilinear,
                enableRandomWrite = true
            };
            if (!noiseVolume.Create())
            {
                Destroy(noiseVolume);
                noiseVolume = null;
                return false;
            }

            int kernel = bake.FindKernel("Bake");
            bake.SetTexture(kernel, NoiseId, noiseVolume);
            bake.SetInt("_Size", size);
            bake.Dispatch(kernel, size / 4, size / 4, size / 4);
            return true;
        }

        private void OnDisable()
        {
            if (skybox != null && skybox.material == sky)
                skybox.material = previousSky;
            if (sky != null)
                Destroy(sky);
            if (noiseVolume != null)
            {
                noiseVolume.Release();
                Destroy(noiseVolume);
            }
            dragging = false;
        }

        private void Update()
        {
            var keyboard = Keyboard.current;
            if (keyboard != null && keyboard.rKey.wasPressedThisFrame)
            {
                ResetSun();
                return;
            }

            if (noiseVolume != null)
                HandleWind(keyboard != null && keyboard.vKey.wasPressedThisFrame,
                    keyboard != null && keyboard.spaceKey.wasPressedThisFrame, Time.deltaTime);

            var mouse = Mouse.current;
            if (mouse == null) return;
            HandlePointer(mouse.position.ReadValue(), mouse.leftButton.wasPressedThisFrame,
                mouse.leftButton.isPressed, new Vector2(Screen.width, Screen.height));
        }

        private void OnApplicationFocus(bool focused)
        {
            if (!focused) dragging = false;
        }

        internal void HandlePointer(Vector2 pixels, bool pressed, bool held, Vector2 size)
        {
            // The preview has its own fixed sun. Even clicking to focus Game
            // must not change the composition while the study is active.
            if (windTime >= 0f || size.x <= 0f || size.y <= 0f) return;
            Vector2 uv = pixels / size;
            if (pressed)
            {
                float hitRadius = Mathf.Max(18f, sunRadius * Mathf.Min(size.x, size.y) * 1.25f);
                dragging = (pixels - sun * size).sqrMagnitude <= hitRadius * hitRadius;
                dragOffset = sun - uv;
                if (dragging) showHint = false;
            }

            if (!dragging) return;
            Vector2 margin = (sunRadius * Mathf.Min(size.x, size.y)) * Vector2.one / size;
            sun = Vector2.Max(margin, Vector2.Min(Vector2.one - margin, uv + dragOffset));
            ApplySun();
            if (!held) dragging = false;
        }

        // A single clock for the field, its self-shadows and the high clouds.
        // Toggling the study off restores even a custom sun placement exactly.
        internal void HandleWind(bool toggle, bool pause, float delta)
        {
            if (toggle)
            {
                if (windTime < 0f)
                {
                    savedSun = sun;
                    sun = WindSun;
                    windTime = 0f;
                }
                else
                {
                    sun = savedSun;
                    windTime = -1f;
                }
                dragging = false;
                windPaused = false;
                ApplySun();
                ShowHint(5f);
            }
            else if (windTime < 0f) return;
            else if (pause)
            {
                if (windTime >= WindDuration)
                {
                    windTime = 0f;
                    windPaused = false;
                }
                else windPaused = !windPaused;
                ShowHint(3f);
            }
            else
            {
                if (windPaused || windTime >= WindDuration) return;
                windTime = Mathf.Min(windTime + delta, WindDuration);
                if (windTime >= WindDuration) ShowHint(5f);
            }
            sky.SetFloat(WindTimeId, windTime);
        }

        private void ResetSun()
        {
            windTime = -1f;
            windPaused = false;
            sky.SetFloat(WindTimeId, windTime);
            sun = initialSun;
            dragging = false;
            ApplySun();
        }

        private void ApplySun()
        {
            sky.SetVector(SunId, new Vector4(sun.x, sun.y, sunRadius, noiseVolume != null ? 1f : 0f));
        }

        private void ShowHint(float seconds)
        {
            showHint = true;
            hideHintAt = Time.unscaledTime + seconds;
        }

        private void OnGUI()
        {
            if (!showHint || Time.unscaledTime >= hideHintAt || Event.current.type != EventType.Repaint)
                return;
            hint ??= new GUIStyle(GUI.skin.label)
            {
                alignment = TextAnchor.MiddleCenter,
                fontSize = 15,
                wordWrap = true,
                normal = { textColor = new Color(0.09f, 0.17f, 0.27f) }
            };
            string text = "Потяни солнце мышью     ·     R  сброс";
            if (windTime >= 0f)
            {
                string action = windTime >= WindDuration ? "повторить" : windPaused ? "продолжить" : "пауза";
                text = "Пробел  " + action + "     ·     V  вернуться на холст     ·     R  сброс";
            }
            else if (noiseVolume != null) text += "     ·     V  порыв ветра";
            var box = new Rect(8f, Screen.height - 64f, Screen.width - 16f, 50f);
            GUI.Label(box, text, hint);
        }
    }
}
