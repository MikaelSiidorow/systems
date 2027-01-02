{
  disko.devices.disk.main = {
    device = "/dev/disk/by-id/nvme-SAMSUNG_MZVL2512HCJQ-00BL7_S64KNE0R113083";
    type = "disk";
    content = {
      type = "gpt";
      partitions = {
        ESP = {
          label = "hestia-ESP";
          size = "1G";
          type = "EF00";
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [ "umask=0077" ];
          };
        };
        root = {
          label = "hestia-root";
          size = "100%";
          content = {
            type = "filesystem";
            format = "xfs";
            extraArgs = [
              "-m"
              "reflink=1,crc=1"
            ];
            mountpoint = "/";
            mountOptions = [ "noatime" ];
          };
        };
      };
    };
  };
}
