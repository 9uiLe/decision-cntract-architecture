# Core の操作保証と実行規則

KMP 版と SwiftUI 版の Core は、型で要求できる前提、操作を受理する条件、外部結果を反映する条件をそれぞれ定めます。画面は受理後に公開状態を購読し、予約や受付の成立を結果から判断します。

KMP 版と SwiftUI 版の Core は、どちらも基盤の `Coordinator` で、前提の照合と進行状態の確保を一つの同期区間に置きます。Port は同期区間の外で呼びます。外部結果は、その操作を基盤がいまも保持しているときだけ反映し、最後の反映と保持の解除は同じ同期区間で行います。[基盤](../operation-policy.md#基盤)要求 ID と受付の試行 ID は、サービスに送った操作の結果を後から照会するために使います。

ロック内で決まるのは Core が受理した順です。独立した参加者の操作は、後から受理した方が先に Port を呼び、先に応答することがあります。外部で成立した順はサービスだけが判断できます。サンプルは競合する操作を待ち行列に積まずに呼び出し時に拒否し、互いの結果を変えない組は両立させます。「順に実行」「合流」「新しい操作を優先」は使っておらず、検証もしていません（[操作の宣言と並行処理](../operation-policy.md)）。結果不明の書き込みには、同じ要求を照会して未成立を確定するまで再試行の Capability を発行しません。

画面更新に使う Swift の `Store.updates()` は最新一件を保持します。予約の receipt は一操作ごとに終端結果を一回だけ保存するため、後から待機を始めてもその結果を読めます。画面の更新通知を、全操作の受付順や完了順を配送する経路には使いません。

判断対象の世代を区別するには、その判断に関係する更新だけを見ます。資格の再確認では、照会前に得た対象別の項目と、応答後の同じ対象の項目を照合します。新しい公開判断を古い応答で上書きするのを防げるので、サンプル全体を貫く `Revision` は導入していません。別々の Core の世代を順に読んでも、一つの時点の事実を確定したことにはなりません。

## 操作ごとの規則

| 操作と必須の入力 | 競合の範囲と処理 | 検査の時点、失効 | 受理と完了 | 保証する箇所 |
| --- | --- | --- | --- | --- |
| 予約作成 `submit(ConfirmedDraftProof)` | 予約 Core の一つの進行枠を占有する。別の予約操作が実行中か、作成結果が不明なら `Busy` | 受理時に現在の確認との同一性と `now < start` を確認する。編集、再確認、受理で元の確認が失効する。要資格なら参加者全員を再確認し、その結果と送信直前に開始時刻を照合する | 受理時に要求 ID と進行状態を確保する。成立、満席、確定した未成立、結果不明、送信前の不許可が完了結果になる | 型と発行は予約 Core。資格の保有と期限は資格 Core。前提、競合、状態の反映は予約 Core。外部での成否はサービス |
| 予約再試行 `retry(RetryReservationCapability)` | 作成と同じ進行枠。現在の未成立または実行中の同じ入力を照合し、重複は `Busy`、失効済みは `Stale` | 受理時に現在の再試行の Capability と `now < start` を確認する。送信前にも作成と同じ前提を確認する。期限・資格の不許可では元の未成立を保持する | 明示的な再試行は新しい要求 ID を確保する。応答を確認できないときは、その新しい要求を照会対象にする | 型、Capability、前提と進行は予約 Core。資格の保有と期限は資格 Core。外部での成否はサービス |
| 予約照会 `checkStatus(LookUpReservationCapability)` | 作成と同じ進行枠。現在の結果不明に対応する Capability を受け付け、実行中の同じ入力は `Busy` | 受理時に Capability を照合する。開催開始後も実行できる。結果不明が続くときは同じ要求 ID の新しい Capability を発行し、元の Capability が失効する | 元の要求 ID で照会する。成立と未成立の確定結果を反映する。記録なしと照会失敗では結果不明を保持する | 型、Capability、要求 ID の継承と反映は予約 Core。元の要求の結果はサービス |
| 予約取消 `cancel(CancelReservationCapability)` | 作成と同じ進行枠。実行中の操作があれば `Busy`。未解決の予約作成結果は保持して、別途成立済みの予約を取り消せる | 受理時に対象の成立記録、現在の取消の Capability、`now < start − 24 時間` を確認する。取消成立で Capability を失効させる。取消失敗時は成立履歴を保持して Capability を更新する | 対象の予約 ID で取消を求める。確認できた取消だけを取消済みとして記録する | 型、Capability、期限と反映は予約 Core。外部での取消成立はサービス |
| 資格確認 `request(ParticipantId, QualificationKind)`、再確認 `verify([EligibilityProof])` | 確認の競合は参加者と資格種別の組ごと。同じ組の確認が進行中なら `Busy`。再確認は独立した観測から結果を返し、開始時に読んだ項目が現在も同じで確認中でないときだけ公開状態へ反映する | 個別確認は結果の判定時点で、再確認は全員分の観測を取得した後に共通の判定時刻で資格を確かめる。`now < expiresAt` の間だけ有効。再確認は入力された資格の Proof と新たな観測の期限を確認する | `request` は受理と完了を分け、`verify` は呼び出しに再確認結果を返す。資格を確認できない場合は資格の Proof を発行しない | 型、発行、期限、公開結果の反映は資格 Core。資格の観測はサービス。予約対象との一致は予約 Core |
| 来場受付 `checkIn(ReservationAdmissionProof)`、`retry(RetryCheckInCapability)`、`checkStatus(LookUpCheckInCapability)` | 予約 ID と参加者 ID の組ごとに進行を確保する。同じ組の進行中は `Busy`。別の参加者は並行できる。結果不明は照会し、確定した未成立だけを再試行できる | 受理時と予約の利用照会後に `start − 30 分 ≤ now < start + 15 分` を確認する。予約、参加者、開催回、観測時刻を照合する。結果照会は受付時間後も可能 | 受理後、予約の現在状態を確かめて受付要求を作る。照会は元の試行 ID を使い、再試行は新しい試行 ID を使う。受付済み、未成立、結果不明、不許可を公開する | 受付対象の発行と利用観測後の取消との照合は予約 Core。時間、競合、Capability、反映は来場受付 Core。外部の一意性と成否はサービス |

## タイムアウト、キャンセル、遅延応答

時間切れは Port 呼び出し単位です。資格再確認や予約の利用照会を含めた操作全体には複数の呼び出しがあり、業務上の受付期限は時計を使って別に判定します。時間切れまでに結果が確認できなかった場合の扱いは操作の種類で変わります。

| 操作 | Port の時間切れ、失敗またはキャンセル | KMP の実行スコープ終了と、遅延応答の扱い |
| --- | --- | --- |
| 予約作成と再試行 | 資格確認ができないときは作成を送らない。作成の結果を確認できない場合は、その要求 ID で結果不明を記録する | 作成 Port の呼び出し前は `NotCreated` にし、再試行なら元の Capability を保持する。呼び出し後は `Unknown`。現在の操作に対応する結果だけを反映する |
| 予約照会 | 元の要求 ID で結果不明を保持し、照会の Capability を更新する | 照会前の `Unknown` に戻し、元の Capability と要求 ID を保持する。完了済みの操作の応答で状態を上書きしない |
| 予約取消 | 成立履歴を保持し、取消の結果が確認できなかったことを記録する | 呼び出し前は開始前の状態に戻す。呼び出し後は成立履歴に `NoResponse` を記録する。完了済みの操作の応答で状態を上書きしない |
| 資格確認 | 確認不能として扱う。再確認で資格の Proof を発行できない場合は `Reverification.Failed` を返す | 受理済みの確認を `Unknown` にする。再確認は開始時の項目との照合により競合する更新を保護する |
| 来場受付 | 予約が確認できなければ受付を作らない。作成送信後の不明は試行 ID で照会する。照会の失敗は元の試行 ID で結果不明を保持する | 作成 Port の呼び出し前は `NotAdmitted` とし、再試行なら元の `NotCreated` を保つ。呼び出し後は `Unknown`。照会を中断した場合は元の Capability を保つ。同じ組の現在の操作に対応する結果だけを反映する |

受理した操作は、Core の実行スコープで実行します。KMP 版は `CoroutineScope`、SwiftUI 版は `ExecutionScope` を使います。すでに終了したスコープでは受理せず、KMP 版は `ScopeEnded`、SwiftUI 版は `Busy` を返します。登録した後にスコープが終了した場合は、操作の本体が未実行でも、宣言した中断の扱いで公開状態を終結させます。

SwiftUI 版では、Core が基盤で公開状態を確保し、実行スコープの `Task` で操作を実行します。予約作成、再試行、照会は `ReservationOperation` を返します。受理時の `OperationReceipt` から、その呼び出し固有の `ReservationCreation` または `ReservationLookup` を待てます。結果不明と未成立に対応する次の Capability も、その結果に付属します。呼び出し側が受領待ちをキャンセルした場合、`result()` は `nil` を返し、Core の Task は続きます。画面は受理結果を処理し、公開状態から表示を更新します。

### Port に求めるキャンセルへの応答

サンプルは、タイムアウト時に Port をキャンセルし、その呼び出しの終了まで所有します。提供する Adapter は協調的にキャンセルに応じる契約です。タイムアウト後に Port が応答しても、時間切れと判断した結果を確定した外部結果に置き換えません。非協調の Port では呼び出しが戻るまで待機が続きます。

タイムアウトと応答の順序を制御した Kotlin と Swift の試作で、二つの方式を比較しました。Port の終了を時間切れ処理の一部として待つ方式では、キャンセルを無視する Port の解放まで結果が返りませんでした。先に結果不明を返し、別の所有者が残った処理を回収する方式では、解放前に結果不明を返しました。どちらの方式でも、時間切れが先なら遅い応答を採用せず、応答が先なら成立を返しました。サンプルは協調キャンセルの Port 契約に合わせ、終了を待つ方式を採用します。

## 画面と外部サービスの境界

画面を閉じることと、受理した操作の実行スコープが終わることは別のイベントです。画面の表示が同じでも、Core が照会の Capability や実行先を更新したら操作入力を更新します。遅れて届いた画面イベントには、そのイベントが取得した Capability を渡します。現在も行使できるかは Core が照合します。[画面操作の更新](ui-operation-updates.md)

受付に使う `CurrentAdmissionProof` は照会時に予約が有効と観測されたことを表します。予約 Core は外部の有効応答を受けた後、同じ予約がローカルですでに取消済みか、取消の応答を待っているかを再確認します。来場受付 Core がこの値を受け取ってから受付サービスが処理するまでにも外部状態は変わり得ます。利用照会中に取消の応答を失い、ローカルでも取消が成立したか確定できない場合、この再確認だけでは応答の新旧を識別できません。サービス間で取消と受付を原子的に判定するには、同じ権威サーバーが条件と更新を一緒に扱う契約が必要です。[判断済みの値が使える時点](contract-evidence.md)

HTTP では、利用状態の表現に結び付いた強い `ETag` を先に観測し、同じリソースに対する変更要求の `If-Match` に渡す方法があります。オリジンサーバーは変更を行う前に条件を評価します。予約の利用状態と受付作成が別リソースなら、その版の検査と受付記録を一緒に行う業務契約が別途必要です。サンプルの Port は観測値を返す契約なので、保証するのは照会時点の確認と Core 内の競合検査までです。[RFC 9110 §13.1.1](https://www.rfc-editor.org/rfc/rfc9110.html#section-13.1.1)

## 言語とライブラリの仕様

| 採用版 | 仕様から分かること | この設計で確かめること |
| --- | --- | --- |
| Swift 6 言語モード。Actor は Swift 5.5 から | Actor の隔離中も、`await` で中断した箇所には別の処理が入る | `await` 前に操作を確保し、再開後は現在の操作と条件を照合する。[SE-0306](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0306-actors.md#actor-reentrancy) |
| Swift 6 言語モードの `TaskGroup`。Package の tools version は 6.0。タイムアウト試作は Swift 6.3 | 子タスクのキャンセルは協調的。グループから戻るにはすべての子タスクの終了が必要 | タイマー側が先に完了しても、Port がキャンセルに応じて終了できることが返却時間の前提になる。[SE-0304](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0304-structured-concurrency.md) · [Swift 6.0 の `TaskGroup` 実装](https://github.com/swiftlang/swift/blob/swift-6.0-RELEASE/stdlib/public/Concurrency/TaskGroup.swift) · [Swift 6.3 の `TaskGroup` 実装](https://github.com/swiftlang/swift/blob/swift-6.3-RELEASE/stdlib/public/Concurrency/TaskGroup.swift) |
| kotlinx.coroutines 1.10.2 の `limitedParallelism` | 並列に実行するコードの数を制限する。`limitedParallelism(1)` を使っても、コルーチンの中断中に別のコルーチンが進める | 操作の競合は Core の状態から判定する。ディスパッチャーの並列度で業務操作の排他を代用できない。[1.10.2 の `CoroutineDispatcher`](https://github.com/Kotlin/kotlinx.coroutines/blob/1.10.2/kotlinx-coroutines-core/common/src/CoroutineDispatcher.kt) |
| kotlinx.coroutines 1.10.2 の `withTimeoutOrNull` | 時間切れはブロックをキャンセルする。協調的に終了するコードで時間切れが効き、キャンセルはブロック終了と競合できる | 応答を確認できない場合の結果と、親 Job の終了を区別する。[1.10.2 の `Timeout`](https://github.com/Kotlin/kotlinx.coroutines/blob/1.10.2/kotlinx-coroutines-core/common/src/Timeout.kt) |
| kotlinx.coroutines 1.10.2 の `CoroutineStart.DEFAULT` と `LAZY` | `DEFAULT` は実行前に Job がキャンセルされると本体に入らない。`LAZY` で明示的に開始しても、開始前のキャンセルにより本体が実行されないことがある | 実行が始まらなくても、受理済みなら公開状態を終結できるよう Job の完了を観測する。[1.10.2 の `CoroutineStart`](https://github.com/Kotlin/kotlinx.coroutines/blob/1.10.2/kotlinx-coroutines-core/common/src/CoroutineStart.kt) |
| kotlinx.coroutines 1.10.2 の `runTest` | テストディスパッチャーの遅延を仮想時刻で進められる。テストが使う単一スレッド上でも中断点で処理を交差させられる | Port の待機点と Core の業務時計を制御し、応答の順、境界時刻、要求回数を観測する。[1.10.2 の `TestBuilders`](https://github.com/Kotlin/kotlinx.coroutines/blob/1.10.2/kotlinx-coroutines-test/common/src/TestBuilders.kt) |

採用版は KMP のバージョンカタログと、SwiftUI サンプルの Package 設定で確認できます。[KMP のバージョンカタログ](../../examples/reservation-mobile/gradle/libs.versions.toml) · [SwiftUI サンプル](../../examples/reservation-ios/README.md)
