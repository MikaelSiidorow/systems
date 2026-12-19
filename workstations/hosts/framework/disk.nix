{ pkgs, ... }:
let
  # wipefs can exit successfully with empty output after a probe I/O error.
  checkDisk = pkgs.runCommandCC "framework-check-disk" { buildInputs = [ pkgs.util-linux ]; } ''
    $CC -Wall -Wextra -o "$out" ${./check-disk.c} -lblkid
    truncate -s 2M test.img
    "$out" test.img
    # An MBR signature or a short read must stop installation.
    printf '\x55\xaa' | dd of=test.img bs=1 seek=510 conv=notrunc status=none
    if "$out" test.img; then exit 1; fi
    truncate -s 0 test.img
    if "$out" test.img; then exit 1; fi
  '';
in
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
         ! ${checkDisk} "$device"; then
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
