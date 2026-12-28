# 開発用インストール

## 更新

```mermaid
flowchart LR
  accTitle: インストールと診断の流れ
  accDescr: 最新のソースを取得し、インストールして診断し、結果に応じて確認する
  pull["git pull"] --> install["install-macos-im.sh"]
  install --> diagnose["diagnose-installation.sh"]
  diagnose --> result{"RESULT"}
  result -- installed-verified --> done["完了"]
  result -- installed-session-unverified --> session["入力セッションを確認"]
  result -- attention --> check["不一致や旧名称アプリを確認"]
  session --> diagnose
```

```sh
git pull
./Scripts/install-macos-im.sh
./Scripts/diagnose-installation.sh
```

インストール先は`~/Library/Input Methods/myim.app`である。

診断結果では次の状態を個別に確認する。

| 出力 | 意味 |
| --- | --- |
| `INSTALL_STATE=matched` | ビルド成果物とインストール内容が一致 |
| `RUN_STATE=running-current` | インストール済みのビルドが現在稼働中 |
| `SESSION_STATE=verified` | `--client-bundle-id`で指定した入力先アプリが現在のビルドで入力セッションを開始済み |
| `SESSION_STATE=current-observed` | 表示された入力先アプリで現在のビルドの入力セッションを確認済み |
| `SESSION_STATE=unverified` | 入力先アプリの入力セッションが未確認 |
| `RUN_STATE=installed-not-running` | インストール済みだが現在は未起動 |
| `RUN_STATE=old-running` | 現行のインストール先以外の入力メソッドが稼働中 |
| `RUN_STATE=stale-executable` | インストール先から起動したプロセスが、置き換え前の実行ファイルで稼働中 |
| `PROCESS_EXECUTABLE` | 実行中プロセスが読み込んだ実行ファイルとインストール済みファイルの一致（`current`、`stale-executable`、`unknown`） |
| `HISTORY_STATE=current-matches-installed` | 起動記録が現在のプロセスと一致 |
| `HISTORY_STATE=last-launch-matches-installed` | 最後に起動したビルドがインストール内容と一致 |
| `LEGACY_STATE=selected` | 旧名称の入力ソースが選択中 |
| `RESULT=attention` | 表示された不一致や旧名称アプリの確認が必要 |
| `RESULT=installed-verified` | インストール、実行中プロセス、表示された入力セッションが一致 |
| `RESULT=installed-session-unverified` | インストールと実行中プロセスは正常だが入力セッションが未確認 |

`runtime-status.json`は最後の起動履歴である。`STATUS=last-launch`だけでは現在稼働中と判断しない。

入力先アプリを指定する場合：

```sh
./Scripts/diagnose-installation.sh \
  --client-bundle-id com.apple.TextEdit
```

別アプリの入力セッション記録は、指定したアプリの検証結果として扱わない。

`installed-session-unverified`の場合は次の順に確認する。

1. 入力ソースを別のものへ切り替え、myimへ戻す
2. 入力欄へフォーカスし直す
3. 未確認のままなら入力先アプリを再起動する
4. 対象のBundle IDを指定して診断を再実行する

入力先アプリの強制終了はインストール処理から行わない。

## コード署名と許可

システム設定の許可は、許可した時点のアプリの署名の要件（designated requirement）と照合される。アドホック署名の要件はビルドごとのcdhashになるため、再ビルドしてインストールするたびに、許可済みと表示されたままで新しいビルドには一致しなくなる場合がある。

`build-macos-ime.sh`の署名IDは次の順に決める。

1. `MYIM_CODE_SIGN_IDENTITY`（リリース用、Hardened Runtimeとタイムスタンプ付き）
2. `~/.config/myim/code-sign-identity`の1行目（開発用、`MYIM_CODE_SIGN_IDENTITY_FILE`で場所を変更可）
3. どちらもない場合はアドホック署名（`CODE_SIGN=adhoc`を警告として表示）

開発用の署名IDを固定する手順：

```sh
security find-identity -v -p codesigning
mkdir -p ~/.config/myim
echo 'Apple Development: 名前 (XXXXXXXXXX)' > ~/.config/myim/code-sign-identity
./Scripts/install-macos-im.sh
```

- 署名IDのファイルがあれば、手動のインストールとエージェントの実装後処理で同じ署名IDを使う
- 指定した署名IDで署名できない場合はビルドを中止し、アドホック署名へ切り替えない
- 署名IDを変えた後の最初のインストールでは、システム設定での再許可が必要になる場合がある
- ビルド出力の`CODE_SIGN_MODE`と`CODE_SIGN_DESIGNATED_REQUIREMENT`、診断結果の`CODE_SIGN_KIND`と`CODE_SIGN_DESIGNATED_REQUIREMENT`で署名を確認できる

### インストール時の署名の確認

`install-macos-im.sh`は、ビルド後、実行中のmyimを終了する前に、インストール済みの`myim.app`と新しいビルドの署名を比べる。

| インストール済み | 新しいビルド | 結果 |
| --- | --- | --- |
| 署名ID | 署名ID（インストール済みの署名要件を満たす） | 続行 |
| 署名ID | 署名ID（署名要件を満たさない） | 中止（`requirement-not-satisfied`） |
| 署名ID | アドホック | 中止（`identity-to-adhoc`） |
| アドホック | 署名ID | 続行（再許可が必要な場合がある） |
| アドホック | アドホック | 続行（従来どおり） |
| Bundle IDが異なる | | 中止（`bundle-identifier-changed`） |

- 再ビルドによるcdhashや実行ファイルのハッシュの変化だけでは中止しない
- 中止した場合は`RESULT=code-signature-changed:<理由>`を表示し、インストール済みのmyimと実行中のプロセスはそのまま残る
- 署名IDの移行など意図した変更なら`MYIM_ACCEPT_CODE_SIGN_CHANGE=1 ./Scripts/install-macos-im.sh`で続行する
  - 移行後はシステム設定での再許可が必要になる場合がある
- 署名IDを読めずにアドホックになった場合は、`MYIM_CODE_SIGN_IDENTITY`か`~/.config/myim/code-sign-identity`を確認して再実行する

### キー送信の許可の復旧

システム設定で許可を求めた後も`CG_PREFLIGHT_POST_EVENT_ACCESS=false`が続く場合、システム設定でmyimを登録し直すだけでは解消しない場合がある。先に診断結果で`CODE_SIGN_KIND`と実行中プロセスのビルドがインストールしたものと一致することを確認し、それでも続く場合だけ次の手順でmyimのキー送信の許可（PostEvent）だけをリセットする。

1. 入力ソースをABCへ切り替える
2. myimを終了する（`pkill -x myim`）
3. `tccutil reset PostEvent io.github.sendarionn.inputmethod.myime`を実行する
4. 入力ソースをmyimへ切り替え、括弧囲みか再変換を使い、表示された許可を承認する

- リセットするのはmyimのPostEventの許可だけ
  - アクセシビリティ、ペースト、他のアプリの許可は変えない
- インストールやmyimの起動時にリセットは自動で行わない

## クリップボード経路の判定

括弧囲み・再変換のクリップボード経路が止まった場合、実行中のmyimが最後に記録した判定を診断結果の`[クリップボード経路]`で確認する。

- `RECORDED_BY=current-process`は現在のmyimプロセスの記録
  - `other-process`は以前のプロセスの記録
- `AX_IS_PROCESS_TRUSTED`は入力欄の確認、`CG_PREFLIGHT_POST_EVENT_ACCESS`はキー送信の判定
- `PASTE_ACCESS_BEHAVIOR`はペーストの許可状態（`always-allow`で利用可能）
- `STAGE`と`OUTCOME`は止まった段階と理由（`readiness`の`needs-accessibility`、`begin`の`focusUnreadable`など）
- `REQUEST_*`はシステムへの許可要求の戻り値

システム設定で許可済みなのに`AX_IS_PROCESS_TRUSTED`か`CG_PREFLIGHT_POST_EVENT_ACCESS`が`false`の場合は、`CODE_SIGN_KIND`と実行中プロセスのビルドを確認する。`CG_PREFLIGHT_POST_EVENT_ACCESS`だけが`false`のまま続く場合は「キー送信の許可の復旧」を参照する。

## 実行中プロセスの更新の確認

インストールの成功は、ファイルの配置だけでなく、実行中のmyimがインストールしたビルドへ切り替わったことまで確認して判定する。

- 実行中プロセスは、実行パス、起動記録のPID・ビルド番号・コミット、読み込んだ実行ファイルのinodeとインストール済みファイルのinodeを組み合わせて照合する
- 照合処理は`Scripts/lib/myim-process-identity.sh`にまとめ、インストーラーと診断スクリプトで共通に使う
- ファイルの置き換え後に、置き換え前の実行ファイルで動くmyimだけを終了させる（終了と置き換えの間にmacOSが旧ファイルから再起動した場合）
- myimが選択中の場合、新しいプロセスの照合に失敗すると、古いプロセスの終了と入力ソースの再選択を最大3回まで繰り返す

インストーラーの結果：

| 出力 | 意味 |
| --- | --- |
| `RESULT=installed-verified` | 実行中プロセスと入力セッションまで一致 |
| `RESULT=installed-session-unverified` | 実行中プロセスまで一致し、入力セッションが未確認 |
| `RESULT=installed-not-selected` | myimが選択されておらず、置き換え前のプロセスも残っていない |
| `RESULT=installed-launch-unverified`（終了コード2） | ファイルは更新済みだが新しいプロセスの起動が未確認で、インストールは未完了 |
| `RESULT=process-update-failed`（終了コード4） | 置き換え前のビルドのプロセスが残り、インストールは未完了 |
| `RESULT=install-already-running` | 別のインストールが実行中 |

`process-update-failed`の場合は、表示された`RUNNING_PROCESS`を確認し、別の入力ソースへ切り替えてから`pkill -x myim`を実行し、myimへ戻して診断を再実行する。

インストールの経過は`~/Library/Caches/myim/install.log`へ追記し、最新2,000行だけを残す。

インストール対象のビルド番号を指定して診断する場合：

```sh
./Scripts/diagnose-installation.sh --expected-build 543
```

## Chromeブックマークの同期

ブックマーク検索はChrome拡張機能から同期した一覧を使う。

1. `./Scripts/install-macos-im.sh`でmyimをインストールする
2. `./Scripts/install-chrome-bookmark-host.sh`を実行する
   - Chromeのユーザー用登録先へ`io.github.sendarionn.myim.bookmarks.json`を作成する
   - ユーザー用登録先へ書き込めない場合は`./Scripts/install-chrome-bookmark-host.sh --system`で`/Library/Google/Chrome/NativeMessagingHosts`へ登録する（管理者パスワードが必要）
3. `chrome://extensions`でデベロッパーモードを有効にし、「パッケージ化されていない拡張機能を読み込む」から`ChromeExtension/myim-bookmarks`を選ぶ
   - 拡張機能IDが`iclmdioflinlagoodmfejdbafcgdgfdm`であることを確認する
4. 拡張機能の「拡張機能のオプション」でプロファイル名を入力し、「保存して同期」を押す
   - 同期結果と件数がオプションページに表示される
   - 接続できない場合は拡張機能アイコンに`!`が表示され、オプションページに原因が表示される
5. 同期する他のプロファイルでも3と4を行う

同期結果は`~/Library/Application Support/myim/bookmarks/`にプロファイルごとに保存される。

## 以前のFirefox対応のクリーンアップ

- Firefox対応は廃止した
- `./Scripts/install-macos-im.sh`を実行すると、以前のバージョンがFirefox用に作ったHost登録、拡張機能のフォルダ、同期済みの`firefox-*.json`、Firefox Developer Editionのmyim用ポリシーが削除される（`FIREFOX_CLEANUP_*`の行に結果が表示される）
- Firefoxに入れた拡張機能は、Firefoxのアドオン画面から削除する

## 旧名称アプリのクリーンアップ

旧名称`my-ime.app`は現行myimと識別子が異なるため直接競合しない。ただしLaunch Servicesへの登録とアプリ本体が残り、再登録や旧版起動の経路になり得る。

`install-macos-im.sh`は、次の条件を全て確認できた旧アプリだけを自動削除する。

- 配置先が`~/Library/Input Methods/my-ime.app`または`/Library/Input Methods/my-ime.app`
- Bundle Identifierが`io.github.sendarionn.my-ime`
- 実行ファイル名が`my-ime`
- 現行`myim.app`と異なるパス
- 旧入力ソースが選択されていない
- 旧`my-ime`プロセスが動作していない

条件を確認できない場合は削除せず、`LEGACY_CLEANUP=skipped`と理由を表示する。システム領域からの削除だけは管理者認証を求める。

削除時は旧入力ソースを無効化し、Launch Servicesの登録を解除してからアプリ本体を削除する。macOSには登録済み入力ソースを直接削除する公開APIがないため、アプリ削除後に入力ソース一覧から消えたことも確認する。

クリーンアップ後の確認：

```sh
./Scripts/diagnose-installation.sh
```

次を確認する。

- `LEGACY_STATE=not-installed`
- 実行中プロセスに`my-ime`がない
- `legacy-registered=0`
- `legacy-enabled=0`
- `legacy-selected=0`

## ログアウトとログイン後の判定

次を確認する。

- `INSTALL_STATE=matched`
- `RUN_STATE=running-current`または入力前の`installed-not-running`
- 現行myim起動後に`HISTORY_STATE=current-matches-installed`
- 実行パスが`~/Library/Input Methods/myim.app/Contents/MacOS/myim`
- ビルド番号とGitコミットがインストール済みアプリと一致
- 旧名称のプロセスが存在しない
- 設定、ユーザー辞書、学習結果が維持されている

ログアウトとログインはスクリプトから自動実行しない。
