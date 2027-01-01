{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  dongleReset = pkgs.writers.writePython3 "zigbee-dongle-reset" { } ''
    import fcntl
    import os
    import struct
    import sys
    import termios
    import time

    fd = os.open(sys.argv[1], os.O_RDWR | os.O_NOCTTY)


    def set_lines(rts):
        bits = struct.unpack(
            "I", fcntl.ioctl(fd, termios.TIOCMGET, struct.pack("I", 0)))[0]
        bits &= ~termios.TIOCM_DTR
        if rts:
            bits |= termios.TIOCM_RTS
        else:
            bits &= ~termios.TIOCM_RTS
        fcntl.ioctl(fd, termios.TIOCMSET, struct.pack("I", bits))


    set_lines(True)
    time.sleep(0.2)
    set_lines(False)
    time.sleep(1)
    os.close(fd)
  '';

  starvationGuard = {
    MemoryMin = "256M";
    CPUWeight = 1000;
  };
in
{
  imports = [ inputs.sops-nix.nixosModules.sops ];

  sops = {
    defaultSopsFile = ../../../secrets/hestia.yaml;
    age = {
      keyFile = "/var/lib/sops-nix/key.txt";
      sshKeyPaths = [ ];
    };
    gnupg.sshKeyPaths = [ ];

    secrets.zigbee2mqtt-secret = {
      owner = "zigbee2mqtt";
      group = "zigbee2mqtt";
      mode = "0400";
      path = "/var/lib/zigbee2mqtt/secret.yaml";
    };
  };

  services.mosquitto = {
    enable = true;
    listeners = [
      {
        address = "127.0.0.1";
        omitPasswordAuth = true;
        acl = [ "topic readwrite #" ];
        settings.listener_allow_anonymous = true;
      }
    ];
  };

  services.zigbee2mqtt = {
    enable = true;
    settings = {
      homeassistant.enabled = true;
      permit_join = false;

      devices = {
        "0xa4c1380ce904ffff" = {
          friendly_name = "living_room_sensor";
          description = "Living room temperature and humidity sensor";
          homeassistant.name = "Living room sensor";
        };
        "0x8c73dafffef5d7c4" = {
          friendly_name = "ac_leak_sensor";
          description = "Air conditioner water leak sensor";
          homeassistant.name = "AC leak sensor";
        };
        "0xa4c13811751affff" = {
          friendly_name = "washing_machine_plug";
          description = "Washing machine smart plug";
          homeassistant.name = "Washing machine plug";
        };
        "0xa4c1380f6c86ffff" = {
          friendly_name = "pc_plug";
          description = "PC smart plug";
          # Only publish these fields on actual reports. Otherwise a cached
          # meter value looks like a fresh observation on every power update.
          filtered_cache = [
            "power"
            "energy"
          ];
          homeassistant.name = "PC plug";
        };
      };

      serial = {
        port = "/dev/serial/by-id/usb-SONOFF_SONOFF_Dongle_Plus_MG24_ea7c162edc9aef1186d2b79061ce3355-if00-port0";
        adapter = "ember";
        baudrate = 115200;
        rtscts = false;
      };

      mqtt.server = "mqtt://127.0.0.1:1883";

      advanced = {
        channel = 25;
        network_key = "!secret.yaml network_key";
        pan_id = 22648;
        ext_pan_id = [
          95
          254
          31
          226
          167
          44
          66
          51
        ];
      };

      frontend = {
        enabled = true;
        host = "0.0.0.0";
        port = 8080;
      };
    };
  };

  # A watchdog reboot keeps USB powered, and the dongle then fails with
  # HOST_FATAL_ERROR. Pulsing RTS resets its EFR32 before every start; as a
  # pre-start step, a missing dongle fails the start and Restart= retries it.
  systemd.services.zigbee2mqtt = {
    after = [ "mosquitto.service" ];
    requires = [ "mosquitto.service" ];
    serviceConfig = {
      ExecStartPre = lib.mkBefore [
        "${dongleReset} ${config.services.zigbee2mqtt.settings.serial.port}"
      ];
    }
    // starvationGuard;
  };

  # The dongle drops the host when an ASH frame goes unacked for a few
  # seconds. Under agent memory pressure zigbee2mqtt was swapped out and
  # missed those acks, so keep it and its broker in RAM and ahead on CPU.
  systemd.services.mosquitto.serviceConfig = starvationGuard;
  # A cgroup's MemoryMin only holds up to what its parent allocates.
  systemd.slices.system.sliceConfig.MemoryMin = "512M";

  networking.firewall.interfaces.enp31s0.allowedTCPPorts = [ 8080 ];
}
