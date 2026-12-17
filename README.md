# VRMRealityKit

VRM 0.x / VRM 1.0 アバターを Apple の **RealityKit**（iOS 18+ / macOS 15+ / visionOS 2+）で読み込み・描画・制御するための、フルスクラッチ Swift 6 / SwiftPM ライブラリです。

## アーキテクチャ

プラットフォーム非依存のパース・マイグレーション・物理演算ロジックを Apple フレームワークから完全に分離した 3 層構造を採用しており、`VRMGLTF` と `VRMCore` は Linux / macOS のどちらでも `swift test` で高速に単体テストできます。

| モジュール | 役割 | 依存 |
| --- | --- | --- |
| **`VRMGLTF`** | GLB バイナリパーサー、glTF 2.0 JSON スキーマ、ストライド/正規化/Sparse Accessor 対応 `GLTFBufferReader` | `Foundation` のみ |
| **`VRMCore`** | VRM 0.x / 1.0 スキーマ、統一 `VRMDocument`、VRM 0.x → 1.0 マイグレーションエンジン、座標系変換、Expression / LookAt / NodeConstraint / SpringBone ランタイム | `VRMGLTF` |
| **`VRMRealityKit`** | `Entity.loadVRM(...)`、`VRMConfiguration`、ECS `Component` 群（`VRMComponent` / `VRMExpressionComponent` / `VRMLookAtComponent` / `VRMSpringBoneComponent` / `VRMHumanoidPoseComponent` / `VRMAnimationComponent`）、`VRMSystem`、MToon 1.0 Metal シェーダー | `VRMCore`, `RealityKit`, `Metal` |

## VRM 互換性マトリクス

すべての VRM 0.x モデルはロード時に VRM 1.0 の統一モデル（`VRMDocument`）へ自動マイグレーションされます。

| 機能 | VRM 1.0 | VRM 0.x（自動マイグレーション） |
| --- | --- | --- |
| 座標系 | `+Z` 前方（右手 Y-up） | `-Z` 前方 → Y 軸 180° 回転で `+Z` へ正規化（頂点・法線・モーフ差分・IBM・SpringBone・LookAt） |
| Humanoid | 55 標準ボーン + 必須 17 ボーン検証 | `humanBones` 配列および親指ボーン命名差分の正規化 |
| Expressions | `VRMC_vrm.expressions`（`isBinary`, `overrideBlink/LookAt/Mouth`, Morph/Color/UV Bind） | `blendShapeMaster`（`joy→happy`, `a→aa`, `blink_l→blinkLeft` 等、`weight/100` 正規化、`mesh→node` 解決） |
| LookAt | `bone` / `expression` モード + 4 方向 RangeMap | `firstPerson.lookAt*` + `firstPersonBoneOffset` 座標変換 |
| FirstPerson | `meshAnnotations`（`auto`/`both`/`firstPersonOnly`/`thirdPersonOnly`） | `firstPerson.meshAnnotations`（`mesh→node` 解決） |
| SpringBone | `VRMC_springBone`（Verlet 積分、Sphere/Capsule Collider、`center` 空間、サブステップ安定化） | `secondaryAnimation`（`stiffiness` 対応、ルートボーンから子階層へチェーン展開、重力/コライダー座標変換） |
| Node Constraints | `VRMC_node_constraint`（`Roll` / `Aim` / `Rotation`、トポロジカルソート・循環参照検出） | — |
| MToon | `VRMC_materials_mtoon`（Metal `CustomMaterial` サーフェスシェーダー + アウトラインジオメトリモディファイア） | `materialProperties`（`VRM/MToon` パラメータ変換） |

> **visionOS でのマテリアル描画**: visionOS では `CustomMaterial` が提供されないため、デフォルトで `PhysicallyBasedMaterial` にフォールバックします。`VRMMaterialProvider` プロトコルを実装して `VRMConfiguration.materialProvider` に渡すことで、独自の `ShaderGraphMaterial` へ差し替え可能です。

## 使い方

### SwiftUI `RealityView` での読み込みと ECS 制御

```swift
import SwiftUI
import RealityKit
import VRMRealityKit

struct AvatarView: View {
    @State private var avatar: Entity?

    var body: some View {
        RealityView { content in
            let entity = try await Entity.loadVRM(named: "Avatar")
            content.add(entity)
            avatar = entity

            // RealityKit ECS コンポーネント経由で表情・視線・風力などを制御
            entity.vrmExpressions?[.happy] = 0.7
            entity.vrmLookAt?.target = .worldPosition(SIMD3<Float>(0, 1.5, 2.0))
            entity.vrmSpringBone?.externalForce = SIMD3<Float>(0.5, 0, 0)
        }
    }
}
```

> **重要（RealityKit の System 登録タイミング）**: RealityKit の `System` は `RealityView` が `Scene` を生成する**前**に登録されている必要があります。アプリ起動時（`App.init()`）に `VRMSystem.registerAll()` を 1 回呼び出しておくと、シーンに追加した VRM `Entity` が毎フレーム VRM 1.0 仕様の更新順序（**Humanoid → Expressions → LookAt → NodeConstraints → SpringBone**）に従って自動更新されます。

### サンプルアプリ（`Example/Example.xcodeproj`）

リポジトリ内の `Example/Example.xcodeproj` を Xcode で開くと（macOS / iOS 対応）、同梱の公式サンプルモデル **Seed-san**（VRM Public License 1.0 / VirtualCast, Inc.）を使って、表情・LookAt・SpringBone・ポーズ・マテリアル切替・任意の `.vrm` ファイル読み込みをすぐに試せます。

### テストの実行

```bash
swift test
```
