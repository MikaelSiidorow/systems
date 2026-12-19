{
  inputs,
  modulesPath,
  pkgs,
  ...
}:
{
  imports = [
    (modulesPath + "/installer/scan/not-detected.nix")
    ./disk.nix
    ./gnome.nix
  ];

  networking.hostName = "framework";
  networking.networkmanager.enable = true;
  time.timeZone = "Europe/Helsinki";

  boot = {
    loader.systemd-boot = {
      enable = true;
      configurationLimit = 8;
    };
    loader.efi.canTouchEfiVariables = true;
    kernelPackages = pkgs.linuxPackages_latest;
    # Storage and keyboards must work before the encrypted root is open.
    initrd.availableKernelModules = [
      "vmd"
      "nvme"
      "xhci_pci"
      "usbhid"
      "intel_lpss_pci"
      "i2c_hid_acpi"
      "hid_multitouch"
    ];
  };
  hardware.enableRedistributableFirmware = true;
  hardware.bluetooth.enable = true;
  zramSwap.enable = true;

  services.xserver.xkb.layout = "fi";
  console = {
    keyMap = "fi"; # Match loadkeys on the installer at the LUKS prompt.
    earlySetup = true;
  };

  # Resolve nixpkgs#... against the same revision as the installed system.
  nix.registry.nixpkgs.flake = inputs.nixpkgs;
  environment.systemPackages = [ pkgs.gnumake ];
  programs.git.enable = true;
  programs.zsh.enable = true;
  users.users.mikaelsiidorow = {
    isNormalUser = true;
    extraGroups = [
      "wheel"
      "networkmanager"
    ];
    shell = pkgs.zsh;
  };

  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    extraSpecialArgs = {
      inherit inputs;
      isDarwin = false;
    };
    users.mikaelsiidorow = {
      imports = [ ../../../modules/home/core ];
      home.stateVersion = "26.11";
    };
  };

  system.stateVersion = "26.11";
}
