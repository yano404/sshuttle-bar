# sshuttle bar 🔗

macOS のメニューバーから [sshuttle](https://github.com/sshuttle/sshuttle) を操作できる軽量なステータスバーアプリです。

![macOS](https://img.shields.io/badge/macOS-12.0%2B-blue)
![Swift](https://img.shields.io/badge/Swift-5.x-orange)
![License](https://img.shields.io/badge/license-MIT-green)

## 機能

- 🔗 メニューバーに常駐（Dockに出ない）
- 📋 複数の接続先を `config.json` で管理
- 👆 Touch ID またはパスワードで認証（ホストごとに設定可能）
- 🔑 `~/.ssh/config` のホスト名解決に対応
- 🔄 設定の再読み込みに対応（再起動不要）
- 🍎 Xcode不要・コマンドラインツールのみでビルド可能

## 必要なもの

- macOS 12.0+
- Xcode Command Line Tools (`xcode-select --install`)
- [sshuttle](https://github.com/sshuttle/sshuttle)

```bash
brew install sshuttle
# または
pip3 install sshuttle
```

## インストール

```bash
# リポジトリをクローン
git clone https://github.com/yourname/sshuttle-bar.git
cd sshuttle-bar

# ビルド & 起動
chmod +x build.sh
./build.sh
```

ビルドすると `sshuttle bar.app` が生成されます。`/Applications` に移動してお使いください。

## Touch ID の有効化

`sudo` で Touch ID を使うには、以下を一度だけ実行してください（macOS Sonoma以降推奨）:

```bash
sudo tee /etc/pam.d/sudo_local << 'EOF'
# sudo_local: local config file which survives system update and is included for sudo
auth       sufficient     pam_tid.so
EOF
```

## 設定

`~/.config/sshuttle-bar/config.json` で接続先を管理します。初回起動時に自動生成されます。

```json
{
  "hosts": [
    {
      "name": "本番サーバー",
      "host": "user@example.com",
      "subnets": ["0/0"],
      "ssh_port": 22,
      "auth": "touchid",
      "extra_args": []
    },
    {
      "name": "開発サーバー",
      "host": "user@dev.example.com",
      "subnets": ["192.168.1.0/24"],
      "ssh_port": 22,
      "auth": "password",
      "extra_args": ["--dns"]
    }
  ]
}
```

### 設定項目

| フィールド | 必須 | 説明 | 例 |
|---|---|---|---|
| `name` | ✅ | メニューに表示する名前 | `"本番サーバー"` |
| `host` | ✅ | SSH接続先（`~/.ssh/config` のホスト名も可） | `"user@example.com"` |
| `subnets` | ✅ | トンネルするサブネット | `["0/0"]` |
| `ssh_port` | | SSHポート番号（デフォルト: 22） | `2222` |
| `auth` | | 認証方式（デフォルト: `"touchid"`） | `"touchid"` / `"password"` |
| `extra_args` | | sshuttleの追加オプション | `["--dns"]` |

### subnets の例

| 値 | 意味 |
|---|---|
| `["0/0"]` | 全トラフィックをトンネル |
| `["192.168.1.0/24"]` | 特定のサブネットのみ |
| `["10.0.0.0/8", "172.16.0.0/12"]` | 複数のサブネット |

## メニュー操作

| 操作 | 説明 |
|---|---|
| 🔗（未接続）→ 🔐（接続中） | 接続状態をアイコンで確認 |
| 接続: ホスト名 | 対象ホストに接続 |
| 切断 | 現在の接続を切断 |
| 設定ファイルを開く | `config.json` をエディタで開く |
| 設定を再読み込み | `config.json` を再読み込み |

## ログイン時に自動起動

システム設定 → 一般 → ログイン項目 → `+` で `sshuttle bar.app` を追加してください。

## トラブルシューティング

**`sshuttle: command not found`**

```bash
brew install sshuttle
```

**SSH鍵が見つからないと言われる**

`~/.ssh/config` の `IdentityFile` に `~` を使っている場合、本アプリが自動的に絶対パスに展開します。問題が続く場合は絶対パスで記載してください。

```
IdentityFile /Users/yourname/.ssh/id_ed25519
```

**初回接続時にホスト鍵の確認が出る**

`StrictHostKeyChecking=accept-new` を設定しているため、初回接続は自動的にホスト鍵を登録します。

**ログの確認**

```bash
cat /tmp/sshuttle_menu.log
```

## 仕組み

- `~/.ssh/config` から `Include` 行を除いた一時ファイルを生成し、`sudo` 実行時にも `~/.ssh/config` のホスト設定が有効になるようにしています
- `IdentityFile` の `~` を絶対パスに展開することで、`sudo`（root）実行時でも正しいSSH鍵が使われます
- Touch ID認証は `/etc/pam.d/sudo_local` の `pam_tid.so` を利用します

## ライセンス

MIT
