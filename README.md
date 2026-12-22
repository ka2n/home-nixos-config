# Home Automation NixOS Configuration - sensors

## 全体構成

| IP | 役割 |
|---|---|
| 192.168.50.200 | Proxmox ホスト |
| 192.168.50.201 | HAOS（VM 101） |
| 192.168.50.202 | SLZB-MR5U（Zigbee アダプタ） |
| 192.168.50.210 | sensors（LXC 100、このリポジトリの対象） |

### sensors のサービス

- **echonetlite2mqtt** - ECHONET Lite to MQTT bridge (Docker) http://192.168.50.210:3000
- **e2m-hass-bridge** - echonetlite2mqtt to Home Assistant bridge（ポート 3001、[カスタマイズ](docs/e2m-hass-bridge-customization.md)）

### HAOS のアドオン（このリポジトリの管理外）

- **mosquitto** - MQTT broker
- **zigbee2mqtt** - Zigbee to MQTT bridge
- **Home-Assistant-Matter-Hub**（RiDDiX 版） - Home Assistant to Matter bridge

## デプロイ手順

sensors の `/etc/nixos` はこのリポジトリの clone です。変更を push してから、sensors に root でログインして実行します。

```bash
cd /etc/nixos
git pull --ff-only
nixos-rebuild switch --flake .#sensors
```

SSH で入れない場合は、Proxmox ホストから `pct enter 100` で入れます。

### 確認

```bash
systemctl status docker-echonetlite2mqtt e2m-hass-bridge
journalctl -u docker-echonetlite2mqtt -f
```

## シークレットの編集

復号鍵は sensors と junior の分だけを登録しています（`secrets/.sops.yaml`）。

```bash
sops secrets/echonetlite2mqtt.env
```

## ディスク容量

sensors で不要ファイルを消しても、Proxmox の thin pool には自動で返却されません。Proxmox ホストで次を実行します。

```bash
pct fstrim 100
lvs -a pve
```
