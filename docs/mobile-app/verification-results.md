# 検証記録

以下の「基準仕様」から「比較 C1〜C3」までは、コミット `30f5e84` の[基準仕様](core-contracts.md)と、そこから個別に実行した変更実験・比較実験の結果です。

![検証記録の4種類と、未実施の範囲。](../assets/mobile-verification-map.svg)

## 操作の寿命と発行境界の検証

`125e0b8` を基準に、外部 Port の開始通知、保留、解放で順序を作った。表の旧実装欄は今回実行した比較を示す。[操作ごとの規則](operation-execution.md)

| 入力と順序 | 旧実装の観測 | 変更後の観測 |
| --- | --- | --- |
| Kotlin の予約利用照会を開始し、同じ予約を取消済みまたは取消中にしてから Active を返す | どちらも `Valid` | 取消済みは `Unavailable(Cancelled)`、取消中は `Unconfirmed`。予約 API の直接呼び出しで再現 |
| Swift の Active 応答後、観測時刻を読む時計から同じ予約の取消を開始 | 取消が受理されても有効な観測を発行 | 観測時刻取得後の保護区間で取消中を確認。古い Active から Proof を発行しない |
| Kotlin の予約受理後、Worker 開始前または作成 Port 呼び出し中に親 Scope を終了 | 両方で `Creating` が残った | 未送信なら未成立、送信に入った後なら元の要求 ID の結果不明。終了後の新規受付は拒否 |
| 独立した Java 21 の利用側から確認済み下書き2種と再試行の Capability 2種を構築 | Kotlin の `internal` コンストラクタ4個を通常の Java ソースから呼べた | 同じ4箇所を javac が private アクセスとして拒否。正規の利用側から手元の Capability を渡す操作はコンパイル可能 |

資格の再確認を二つ保留して逆順に解放するテストでは、それぞれの返値と最終公開状態を別々に照合する。時間切れでは非協調 Port を手動解放し、遅い未成立応答を結果不明に適用しないことを検査する。Swift の予約 receipt では待機者のキャンセル後にも他の待機者が同じ成立結果を受け取ることを確認する。

Swift では、公開 `Store` の購読解除と更新を並行させる試験も行った。変更前は二回とも5秒の上限で停止した。更新順を守るロックと、購読者を登録・削除するロックを分けた後は、最適化ビルドで購読解除と更新20,000組を三回完走し、並行更新10,000件でも届いた値の順序と最終値が一致した。この試験は観測した競合の回帰を検査するもので、全スケジュールを網羅するものではない。

### 今回実行した検査

| 対象 | 環境と結果 |
| --- | --- |
| Kotlin モバイル | Kotlin 2.3.21 と kotlinx.coroutines 1.10.2。Gradle JVM の予約 Core 56、資格 Core 9、来場受付 Core 18、シミュレーター28、Compose UI 18 が通過。UI には実際のクリック試験を含む |
| 型と依存 | Kotlin/Java の独立コンパイル契約25件、detekt ルール58件、Android conformance 9件が通過。Swift の公開コンストラクタ変異は、意図した資格の Proof の偽造負例だけを通してしまうことを確認 |
| Swift パッケージ | Swift 6.3、Linux 検証用ロックで Kernel 8、予約 Core 45、資格 Core 9、来場受付 Core 16、シミュレーター31が通過。Kernel と予約 Core は最適化構成でも通過。境界検査ツールの単体テスト21件と SwiftLint 0.65.1 を実行 |
| 仕様変更 H〜L・比較 C1〜C3 | それぞれ隔離コピーで検証スクリプトを最後まで実行。各段階の期待診断、修正後のテストと変更範囲を照合。I の Android conformance は javac を含む Temurin 21 に切り替えて通過 |
| Android | API 37 用のデバッグ APK をビルドし署名を確認。対象13個の detekt 実行で本体の指摘は0件。KVM のない環境でソフトウェアエミュレーターの起動を試したが、8分後も ADB は offline、画面は 0×0 のため端末上の操作は未検証 |
| Plugin | 同梱文書の内容、参照索引、概要図の再生成一致を検査。Python 3.12 のテスト89件通過。Nix devShell は環境に `nix` がなく未実行 |

### 再実行

KMP は `examples/reservation-mobile` で次を実行する。実スレッドで受付と終了を重ねる検査は予約 Core の `jvmTest` に含まれる。仮想時刻を使う共通テストは開始順と応答順を指定している。

```sh
./gradlew :reservation-core:jvmTest :eligibility-core:jvmTest :checkin-core:jvmTest \
  :adapter-simulator:jvmTest :ui:jvmTest :compile-contracts:test :detekt-rules:test
```

Swift は macOS で `examples/reservation-ios/Tools/check.sh` を使う。今回の Linux 環境では Apple の `os` モジュールを提供できないため、Core の動作テストに限り、同じロック API を Foundation の `NSLock` で実装した検証用モジュールをリンクした。Apple 製のロック、SwiftUI の描画、iOS Simulator の操作はこの結果の範囲外。

## 基準仕様

| 検証 | 確認したこと |
| --- | --- |
| コンパイル契約 | 独立した JVM コンパイルで正規の利用例1件に成功。Proof や Capability の偽造、成立記録と現在の観測の混同を含む負例15件は、ファイル・行・診断 ID が一致 |
| 依存関係・detekt | 汎用ルールとプロダクト固有ルールのテスト49件。Android で実行する conformance 9件で、意図した違反23件と禁止モジュール参照を確認 |
| Core・シミュレーター・画面状態 | JVM と iOS Simulator 向け Kotlin/Native で各102件。参加資格7、予約46、来場受付16、シミュレーター27、画面状態6 |
| 同じ型で起きる誤判断 | コピーで取消期限の `>=` を `>` に変えると、予約テスト46件のうち期限ちょうどの1件が失敗。観測時刻の区間照合を外すと、古い資格確認1件と古い予約確認2件の再利用を拒否するテストが失敗 |

資格確認は対象者と種別を照合し、予約を初回送信・再試行する直前に全員分の期限を再確認します。再確認で把握した最新の資格状態を画面へ反映します。確認中の別の操作が更新した状態は保持します。

受付では、別の予約にしか含まれない参加者と、予約が結果不明の参加者について作成要求が発生しないことを確認しました。開催72時間前に成立して48時間前に取り消した予約は、開催20分前の受付時間内に古い参加者情報を渡しても、受付要求と記録が増えません。取消の応答を失った場合も、サービスの現在状態を使います。予約時に2人とも資格があり、来場時には一方が失効している場合、基準仕様では2人とも受け付けられます。

[Kotlin/JVM サンプル](../../examples/reservation-jvm/README.md)では、正例9件、誤用4件、課題 A の画面状態への変換で `NO_ELSE_IN_WHEN` を確認しました。F の結果は上の表にあります。[課題 A〜G の確認項目](../verification.md#予約アプリで評価する変更)

## OS ごとの操作

| 対象 | ビルドと操作 |
| --- | --- |
| Android | API 36 エミュレーター用 APK で2人の資格確認と予約、受付開始時刻での受付、背景化からの復帰、元の受付要求の照会を確認。システムの戻る操作で検証用画面から予約へ復帰 |
| iOS | Xcode 27.0 で iOS 27.0 Simulator 向けアプリをビルド。通常起動と起動引数による検証画面の切り替え、予約、受付、背景化からの復帰と照会を確認。Kotlin の iOS 実機ターゲットは共通フレームワークのリンクまで |

受付の応答だけが失われた設定で、照会後に佐藤さんだけが受付済みとなり、鈴木さんは未受付のままでした。両 OS とも予約1件、受付作成1回、受付照会1回、受付記録1件を観測しました。

## 変更実験 H〜L

各課題は同じ基準ソースから個別に実行しました。ソースの SHA-256 は `a3a8eaaae0c6ed0731e56abd8ecca4b87b240d7dff9cd37f34e3c195285ae1e0` です。Kotlin 2.3.21 の JVM 診断、対応後のテスト、差分の範囲を照合しました。

| 課題 | 未対応を検出した箇所 | 対応後と変更範囲 |
| --- | --- | --- |
| [H](../experiments/h-suspended-qualification.md) | 予約前の判断、資格の観測を解釈する2箇所、画面への変換と拒否理由の表示に `NO_ELSE_IN_WHEN` | 一時停止中の予約作成は0回。成立済み予約は受付可能。予約の送信処理と来場受付 Core を維持 |
| [I](../experiments/i-check-in-qualification.md) | 成立時の参加者情報だけを渡す `ReservationViewModel.kt:74:116` に `ARGUMENT_TYPE_MISMATCH`。拒否理由を表示する `Messages.kt:93:45` に `NO_ELSE_IN_WHEN` | 来場時に資格がある A だけを受付。別人・別種別、未取得、期限切れ、確認不能を区別。資格不要で成立した予約の受付、参加資格 Core の判定、予約 Core の成立・取消を維持 |
| [J](../experiments/j-suspended-reservation.md) | `ReservationCore.admission`、その修正後の `Messages.unavailableMessage` に `NO_ELSE_IN_WHEN` | 停止前の受付と予約履歴を保持し、停止後の新規受付は作成しない。期限内の取消は可能。来場受付と参加資格の Core を維持 |
| [K](../experiments/k-required-qualification.md) | `ReservationViewModel.confirm` に残した従来の資格不要の呼び出し2件に `UNRESOLVED_REFERENCE` | 通常回の新規予約に「基礎安全講習修了」を要求。旧予約の成立履歴と受付を維持。参加資格と来場受付の Core の実装を維持 |
| [L](../experiments/l-qualification-wire-format.md) | `QualificationWire.kt` と `Simulator.kt` に残した旧フィールドの名前付き引数に `NAMED_PARAMETER_NOT_FOUND` と `NO_VALUE_FOR_PARAMETER` | 旧形式と新形式の入力をそれぞれ同じ資格・有効期限に変換。版の取り違え、未知のコード、不正な期限は有効と判断しない。差分は Adapter とそのテスト内 |

## 比較 C1〜C3

| 比較 | 通常構成で観測する診断 | 制約を弱めた構成で観測する結果 |
| --- | --- | --- |
| C1 | 一時停止に未対応の `Projection.kt:68:71` で `NO_ELSE_IN_WHEN` | `else` を追加すると Kotlin のコンパイルに成功し、detekt は `Projection.kt:72:5` に `ExhaustiveDecisionWhen` を1件報告 |
| C2 | 発行元とは別のモジュールから資格の Proof を直接作る `ForgeEligibilityProof.kt` で `INVISIBLE_REFERENCE` | コンストラクタを公開すると同じコードがコンパイル可能になり、その利用コードを拒否するテストだけが失敗 |
| C3 | 課題 I で、要資格予約の受付に資格の Proof を渡さない `CheckInWithoutQualification.kt` で `ARGUMENT_TYPE_MISMATCH` | 引数1つの互換操作を追加すると同じコードがコンパイル可能になり、その利用コードを拒否するテストだけが失敗 |

比較の外側では、期待する失敗だけが起きたことを照合します。各比較の実行方法は [判断契約の制約を弱める比較](../experiments/contract-comparisons.md) にあります。

## 再現手順

現在のチェックアウトで同じ検査を実行する手順です。Android 用の Nix シェルを使ってください。iOS のビルドは Xcode とシミュレーターがある macOS で行います。Nix シェル内の `DEVELOPER_DIR` は実行手順に沿って設定してください。[実行手順](setup.md#ビルド時の検査を実行する)

```sh
cd examples/reservation-mobile
./gradlew check :app:assembleDebug \
  :shared:linkDebugFrameworkIosSimulatorArm64 :shared:linkDebugFrameworkIosArm64
```

H〜L の段階と期待する診断は、[変更実験の各 `steps.json`](../../examples/reservation-mobile/verification/experiments/) に記載しています。実行すると、診断、成功したテスト、変更範囲が指定した出力先に保存されます。[変更実験の実行手順](../verification.md#3つの-core-を使う変更実験) · [比較実験の実行手順](../experiments/contract-comparisons.md#実行)

このページの端末検証はエミュレーターとシミュレーターでの操作です。物理端末では実施していません。外部サービスの観測はシミュレーターの記録に基づきます。 [SwiftUI と Compose の画面操作の更新に関する検証](ui-operation-updates.md)
