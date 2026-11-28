# 3つの Core の判断契約

参加資格 Core は資格を使えるかを決めます。予約 Core はその資格で参加者全員の予約を進められるかを決めます。来場受付 Core は、現在有効な予約を使って、その参加者をいま受け付けられるかを決めます。

![3つの Core、各 Port とシミュレーター、プレゼンテーション、組み立ての依存方向](../assets/core-contracts.svg)

図の矢印は、参照する側から静的なソース依存先を指します。予約 Core は参加資格 Core の公開契約を参照し、来場受付 Core は予約 Core の公開契約を参照します。基準仕様の来場受付 Core から参加資格 Core への依存はありません。

| 所有者 | その Core が決めること | その Core が発行するもの |
| --- | --- | --- |
| `:eligibility-core` | 資格の保有、種別、有効期限 | 対象の参加者と資格種別に結び付いた `EligibilityProof` |
| `:reservation-core` | 下書き、参加者全員の資格充足、送信、照会、取消、来場に使える予約か | `ConfirmedDraftProof`、予約の Capability、成立時の参加者を表す `ReservationAdmissionProof`、照会時点の有効性を表す `CurrentAdmissionProof` |
| `:checkin-core` | 受付時間、受付の成立、同じ予約・参加者の重複、元の要求の照会と再試行 | 元の受付に結び付いた `LookUpCheckInCapability` と `RetryCheckInCapability` |

外部サービスの Port は、操作を必要とする Core が所有します。`:adapter-simulator` は Port を実装し、`:shared` が各 Core に渡します。`:ui` は Core の結果から画面状態を作ります。`:kernel` には、共有する識別子、時計、契約に付ける注釈を置きます。

Capability と Proof は発行元 Core のコンパイル境界内で生成します。発行権限の静的検査に加え、値を使う時点で対象や時刻を確認します。予約の作成・再試行では、参加資格 Core がサービスから全員分の資格の観測を取り直し、一つの判定時刻で期限を照合します。予約 Core は参加者集合と資格種別を照合します。

予約の成立記録は成立時の資格条件を保持します。来場受付 Core は、予約 Core が確認した予約の有効性を受け取り、受付時間を判定してから受付を作成します。[来場受付の条件](check-in.md)

![来場受付の呼び出しと成立時・照会時の値の受け渡し](../assets/check-in-contract.svg)

図の実線は結果の受け渡し、破線は実行時の呼び出しです。

## 変更に対応する箇所

| 変更 | 再判断する所有者と箇所 | 判断結果を使う箇所 |
| --- | --- | --- |
| H の資格停止 | 参加資格 Core がサービス観測を解釈する。予約 Core の `readinessOfOutcome` が予約に使えるかを判断し、UI の `projectOutcome` が表示を選ぶ | 予約作成は送信前の再確認から可否を受け取る。基準仕様の来場受付は予約の現在状態を使う |
| J の予約利用停止 | 予約 Core の `admission` がサービス観測を解釈する。UI の `unavailableMessage` が利用停止の説明を選ぶ | 来場受付 Core は利用できない理由を画面へ渡す。成立履歴と既存受付は保持する |

- [参加資格の要件](qualification.md)
- [来場受付の要件](check-in.md)
- [画面と操作](screens.md)

各契約の発行条件、再確認のタイミング、保証を検証する方法は [判断済みの値が使える時点](contract-evidence.md) に記載しています。
各操作の競合範囲、受理と完了、時間切れと外部サービスの扱いは [Core の操作保証と実行規則](operation-execution.md) に記載しています。
