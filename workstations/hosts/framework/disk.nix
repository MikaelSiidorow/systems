{
  disko.devices.disk.framework = {
    type = "disk";
    # Created manually on the live USB. Boot uses GPT labels.
    device = "/dev/framework-install";
    destroy = false;
    # Disko can reuse or modify existing partitions before it prompts for LUKS.
    preCreateHook = ''
      if ! types=$(lsblk --raw --noheadings --output TYPE "$device") ||
         [ "$types" != disk ] ||
         ! signatures=$(wipefs --no-act --noheadings --output TYPE "$device") ||
         [ -n "$signatures" ]; then
        echo "Refusing to partition $device. Expected a blank whole disk." >&2
        exit 1
      fi
    '';
    content = {
      type = "gpt";
      partitions = {
        ESP = {
          size = "2G";
          type = "EF00";
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [ "umask=0077" ];
          };
        };
        system = {
          size = "100%";
          content = {
            type = "luks";
            name = "cryptroot";
            extraFormatArgs = [
              "--type"
              "luks2"
            ];
            content = {
              type = "btrfs";
              subvolumes =
                let
                  volume = mountpoint: {
                    inherit mountpoint;
                    mountOptions = [ "compress=zstd:1" ];
                  };
                in
                {
                  "@root" = volume "/";
                  "@home" = volume "/home";
                  "@nix" = volume "/nix";
                };
            };
          };
        };
      };
    };
  };
}
