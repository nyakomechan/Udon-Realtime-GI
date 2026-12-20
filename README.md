# Udon-Realtime-GI

VRChat ワールド（Built-in Render Pipeline / UdonSharp）向けの、`VRCGraphics.Blit` と 2D テクスチャアトラス展開を用いた軽量なリアルタイム GI（時間分散型 LPV: Light Propagation Volumes）の実装です。

![Realtime GI Preview](Assets/RealtimeGI/GI_Preview.png)

## 特徴
- **`VRCGraphics.Blit` ダブルバッファリング**: `RenderTexture(256, 128, 0, RenderTextureFormat.ARGBHalf)` のピンポン更新による純 Fragment Shader GPGPU 実装。
- **複数ピクセルパッキング（2×1）**: `32×16×32` の 3D ボクセルグリッドを `4×4` タイル展開し、1 ボクセルあたり 2 ピクセル（`L0 RGB` + `L1 指向性ベクトル`）を 1 回の `Blit` で更新。
- **時間分散伝播**: 毎フレーム 1〜2 ステップずつ 6 近傍へ伝播させることで、VR 環境でも低負荷に間接光が回り込む設計。
- **グローバル配布**: `VRCShader.SetGlobalTexture("_UdonGI_Store", ...)` により、ワールドだけでなくアバター側のシェーダーからもリアルタイム GI を参照可能。
- **Meta Quest 対応設計**: 計算シェーダーに `ZTest Always Cull Off ZWrite Off`、出力 `RenderTexture` に `depth = 0` および `ARGBHalf` を採用。

## ファイル構成
- `Assets/RealtimeGI/Shaders/GICore.cginc` — 3D↔2D 座標変換、ピクセル取得ヘルパー、法線バイアス付きトリリニア L1 SH サンプリング関数 `sampleRealtimeGI()`
- `Assets/RealtimeGI/Shaders/GIUpdate.shader` — `VRCGraphics.Blit` 用の動的ライト注入＋前方指向性 LPV 伝播シェーダー
- `Assets/RealtimeGI/Shaders/GISurfaceLit.shader` — `_UdonGI_Store` を参照するサンプルサーフェスシェーダー
- `Assets/RealtimeGI/Scripts/RealtimeGIManager.cs` — UdonSharp 制御スクリプト（ピンポン RT 管理・動的 Point Light 最大 8 灯注入・グローバル配布）
- `Assets/RealtimeGI/Editor/GIOcclusionBaker.cs` — 静的コライダーからの遮蔽マップベイク・自動定量検証・デモシーン生成ツール
- `Assets/RealtimeGI/RealtimeGI_TestScene.unity` — 検証用デモシーン

## 使い方
1. `Assets/RealtimeGI/` を VRChat Worlds SDK（UdonSharp）導入済みの Unity 2022.3 プロジェクトへ配置します。
2. メニュー `RealtimeGI > Create Demo Test Scene` でデモシーンを生成するか、既存シーンに `RealtimeGIManager` を配置して `GI_UpdateMat.mat` と動的 `Light[]` を割り当てます。
3. メニュー `RealtimeGI > Bake Static Occlusion From Scene` で静的遮蔽マップ（`StaticOcclusionMap.png`）をベイクします。
4. マテリアルに `RealtimeGI/SurfaceLit` を適用（またはカスタムシェーダーから `GICore.cginc` の `sampleRealtimeGI(worldPos, worldNormal)` を呼び出し）します。

## 自動定量検証結果（Unity 2022.3.22f1 / VRC SDK Worlds 3.10.7）
メニュー `RealtimeGI > Run Automated Verification`（24 ステップ伝播）にて以下を確認済み:
- **光源注入**: 光源ボクセル `(12, 8, 16)` で `L0 = (9.8672, 1.9736, 0.9868)`
- **空間伝播**: 左 3 ボクセル `(9, 8, 16)` で `L0.r = 0.63184`、右 2 ボクセル `(14, 8, 16)` で `L0.r = 1.24609`
- **L1 SH 方向性**: 左側 `L1.x = -0.13013 (< 0)`、右側 `L1.x = +0.29565 (> 0)`
- **静的遮蔽**: 遮蔽壁内部・壁裏ともに `L0.r = 0.000000`
- **数値安定性**: 全 `256×128` ピクセルで `NaN/Inf = 0`、最大絶対値 `9.8672`
