{ config, pkgs, lib, inputs, modulesPath, ... }:

{
  imports = [
    ./hardware-configuration.nix
    (modulesPath + "/virtualisation/proxmox-lxc.nix")
  ];

  # Proxmox LXC specific options
  proxmoxLXC = {
    manageNetwork = false;   # ネットワークはProxmoxで管理
    manageHostName = true;   # ホスト名はNixで管理
  };

  # System basics
  boot.loader.grub.enable = false;
  boot.loader.systemd-boot.enable = false;  # LXC doesn't need bootloader

  # LXC container specific - suppress kernel filesystem mounts
  systemd.suppressedSystemUnits = [
    "dev-mqueue.mount"
    "sys-kernel-debug.mount"
    "sys-fs-fuse-connections.mount"
  ];

  networking.hostName = "sensors";

  # Timezone and locale
  time.timeZone = "Asia/Tokyo";
  i18n.defaultLocale = "en_US.UTF-8";

  # Network configuration
  networking = {
    enableIPv6 = true;
    firewall = {
      enable = true;
      allowedTCPPorts = [
        3000   # echonetlite2mqtt UI
        3001   # e2m-hass-bridge UI
      ];
      allowedUDPPorts = [
        3610   # ECHONET Lite standard port
        5353   # mDNS
      ];
    };
  };

  # mDNS (sensors.local)
  services.avahi = {
    enable = true;
    nssmdns4 = true;
    nssmdns6 = true;
    openFirewall = true;
    settings = {
      publish = {
        disable-publishing = false;
        publish-addresses = true;
        publish-workstation = true;
      };
      # Enable mDNS reflection for LXC containers
      reflector.enable-reflector = true;
    };
  };

  # Secrets management with sops-nix
  sops = {
    defaultSopsFile = ./secrets/secrets.yaml;
    age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];

    secrets = {
      # OCI container environment files
      echonetlite2mqtt-env = {
        format = "dotenv";
        sopsFile = ./secrets/echonetlite2mqtt.env;
      };

      # e2m-hass-bridge
      e2m-hass-bridge-env = {
        format = "dotenv";
        sopsFile = ./secrets/e2m-hass-bridge.env;
      };
    };
  };

  # OCI Containers setup
  virtualisation.oci-containers = {
    backend = "docker";

    containers = {
      # echonetlite2mqtt
      echonetlite2mqtt = {
        image = "banban525/echonetlite2mqtt:v3.7.3";
        autoStart = true;

        extraOptions = [
          "--network=host"  # required for ECHONET Lite UDP multicast
          # メモリリークでホスト全体を巻き込む前に、このコンテナだけを再起動させる
          "--memory=512m"
          "--memory-swap=512m"
        ];

        environment = {
          MQTT_BROKER = "mqtt://192.168.50.201:1883";
          MQTT_USERNAME = "echonetlite2mqtt";
          ECHONET_TARGET_NETWORK = "192.168.50.0/24";
          # エアコンのWi-Fiは取りこぼしが多く、起動時の探索だけでは機器が欠けたり
          # 仮のIDで二重登録されたりするため、IPを明示して応答も長めに待つ
          ECHONET_DEVICE_IP_LIST = lib.concatStringsSep "," [
            "192.168.50.57"   # エアコン（富士通ゼネラル）
            "192.168.50.95"   # エアコン（富士通ゼネラル）
            "192.168.50.156"  # エアコン（三菱電機）
            "192.168.50.83"   # 分電盤、太陽光発電（パナソニック）
            "192.168.50.165"  # 給湯器、床暖房、ガスメータ（リンナイ）
          ];
          ECHONET_COMMAND_TIMEOUT = "10000";
          REST_API_PORT = "3000";
        };

        environmentFiles = [
          config.sops.secrets.echonetlite2mqtt-env.path
        ];

        volumes = [
          "/var/lib/echonetlite2mqtt:/data"
        ];
      };
    };
  };

  # Docker daemon
  virtualisation.docker = {
    enable = true;
    daemon.settings = {
      registry-mirrors = [ "https://mirror.gcr.io" ];
    };
  };

  # e2m-hass-bridge service
  systemd.services.e2m-hass-bridge = let
    # Custom packages
    e2m-hass-bridge = pkgs.callPackage ./pkgs/e2m-hass-bridge/package.nix {};

    # e2m-hass-bridge device configuration override
    # カスタマイズガイド: docs/e2m-hass-bridge-customization.md
    # 元の設定: external-docs/e2m-hass-bridge/src/deviceConfig.ts
    # 調査結果: external-docs/echonet-device-investigation-summary.md
    #
    # メーカーコード検索: https://echonet-lite.ka2n.dev/
    #   主要メーカー: 00000b=Panasonic, 000006=Mitsubishi, 00008a=Fujitsu General
    #
    # マージルール:
    #   - オブジェクト: 再帰的にマージ（部分的な変更が可能）
    #   - 配列: 完全置換（元の値も含めて全て記述する必要あり）
    #   - 未指定のキー: 元の設定を保持
    e2m-hass-bridge-device-config = pkgs.writeText "e2m-device-config.json" (builtins.toJSON {
      # パナソニック（太陽光発電、分電盤メーター）
      "00000b" = {
        autoRequestProperties = {
          # 太陽光発電の定期更新（HASSエネルギータブ対応）
          pvPowerGeneration = [
            "instantaneousElectricPowerGeneration"  # 0xE0 - 瞬時発電電力（W）
            "cumulativeElectricEnergyOfGeneration"  # 0xE1 - 累積発電電力量（kWh）
          ];
          # 分電盤メーターの定期更新（買電/売電データ）
          powerDistributionBoardMetering = [
            "normalDirectionCumulativeElectricEnergy"   # 買電累積（kWh）
            "reverseDirectionCumulativeElectricEnergy"  # 売電累積（kWh）
            "instantaneousElectricPower"                # 瞬時電力（W）
          ];
        };
      };

      # 三菱電機（霧ヶ峰エアコン）
      "000006" = {
        override = {
          composite = {
            climate = {
              min_temp = 16;
              max_temp = 30;
              icon = "mdi:air-conditioner";
            };
          };
        };
        autoRequestProperties = {
          homeAirConditioner = [
            "operationStatus"              # 0x80 - 動作状態
            "operationMode"                # 0xB0 - 運転モード
            "targetTemperature"            # 0xB3 - 設定温度
            "roomTemperature"              # 0xBB - 室内温度
            "airFlowLevel"                 # 0xA0 - 風量設定
            "airFlowDirectionVertical"     # 0xA4 - 風向（上下）
            "automaticControlAirFlowDirection" # 0xA1 - 風向自動設定
          ];
        };
        climate = {
          fanmodeMapping = {
            command = {
              auto = "auto";
              "1" = "1";
              "2" = "2";
              "3" = "3";
              "4" = "4";
              "5" = "5";
            };
            state = {
              auto = "auto";
              "1" = "1";
              "2" = "2";
              "3" = "3";
              "4" = "4";
              "5" = "5";
            };
          };
        };
      };

      # 富士通ゼネラル（ノクリアエアコン）
      "00008a" = {
        override = {
          composite = {
            climate = {
              min_temp = 16;
              max_temp = 30;
              icon = "mdi:air-conditioner";
            };
          };
        };
        autoRequestProperties = {
          homeAirConditioner = [
            "operationStatus"              # 0x80
            "operationMode"                # 0xB0
            "targetTemperature"            # 0xB3
            "roomTemperature"              # 0xBB
            "airFlowLevel"                 # 0xA0
            "airFlowDirectionVertical"     # 0xA4
            "automaticControlAirFlowDirection" # 0xA1
            "humidity"                     # 0xBA（対応機種のみ）
          ];
        };
        climate = {
          fanmodeMapping = {
            command = {
              auto = "auto";
              "1" = "1";
              "2" = "2";
              "3" = "3";
              "4" = "4";
              "5" = "5";
            };
            state = {
              auto = "auto";
              "1" = "1";
              "2" = "2";
              "3" = "3";
              "4" = "4";
              "5" = "5";
            };
          };
        };
      };

      # リンナイ（ガスメータ、床暖房、給湯器）
      "000059" = {
        autoRequestProperties = {
          gasMeter = [
            "operationStatus"
            # うまく device_class=gasとして 認識されないので、stateを使った Template Sensor としてHAS側で再定義しています。
            "cumulativeGasConsumption"
          ];
          floorHeater = [
            "operationStatus"      # 0x80 - オンオフ
            "setTemperature"       # 0xB3 - 設定温度
          ];
          hybridWaterHeater = [
            "remainingWater"       # 0xE1 - 残湯量
          ];
        };
      };
    });
  in {
    description = "Bridge between echonetlite2mqtt and Home Assistant";
    after = [ "network.target" ];
    wantedBy = [ "multi-user.target" ];

    environment = {
      MQTT_BROKER = "mqtt://192.168.50.201:1883";
      MQTT_USERNAME = "e2m-hass-bridge";
      ECHONETLITE2MQTT_BASE_TOPIC = "echonetlite2mqtt/elapi/v2/devices";
      HA_DISCOVERY_PREFIX = "homeassistant";
      PORT = "3001";
      LOG_LEVEL = "info";
      DESCRIPTION_LANGUAGE = "ja";
      MQTT_TASK_INTERVAL = "100";
      AUTO_REQUEST_INTERVAL = "60000";  # 60秒（エアコンと太陽光発電の定期更新）
      DEVICE_CONFIG_OVERRIDE_PATH = "${e2m-hass-bridge-device-config}";
    };

    serviceConfig = {
      EnvironmentFile = config.sops.secrets.e2m-hass-bridge-env.path;
      Type = "simple";
      ExecStart = "${e2m-hass-bridge}/bin/e2m-hass-bridge";
      Restart = "always";
      RestartSec = "10s";

      DynamicUser = true;
      StateDirectory = "e2m-hass-bridge";
      WorkingDirectory = "/var/lib/e2m-hass-bridge";

      # Security hardening
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      ReadWritePaths = [ "/var/lib/e2m-hass-bridge" ];
      PrivateNetwork = false;

      StandardOutput = "journal";
      StandardError = "journal";
    };
  };

  # System packages
  environment.systemPackages = with pkgs; [
    wget
    curl
    git
    mosquitto  # For mosquitto_pub/sub tools
    age        # For sops-nix
    sops
  ];

  # Nix store の自動最適化（重複ファイルをhardlink化して容量削減）
  nix.optimise.automatic = true;

  # 古い世代を残し続けるとProxmoxのthin poolを圧迫する
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 30d";
  };

  services.journald.settings.Journal.SystemMaxUse = "300M";

  # Tailscale
  services.tailscale.enable = true;

  # SSH
  services.openssh = {
    enable = true;
    settings = {
      PermitRootLogin = "prohibit-password";
    };
  };

  system.stateVersion = "25.11"; # Did you read the comment?
}
