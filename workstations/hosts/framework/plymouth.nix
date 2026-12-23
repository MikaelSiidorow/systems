{ config, pkgs, ... }:
let
  inherit (config.boot.plymouth) package logo;
  theme = pkgs.runCommand "framework-plymouth" { nativeBuildInputs = [ pkgs.imagemagick ]; } ''
    base=${package}/share/plymouth/themes
    dir=$out/share/plymouth/themes/framework
    mkdir -p "$dir"
    cd "$dir"
    cp "$base"/spinner/*.png .
    rm lock.png entry.png
    cp ${logo} watermark.png
    substitute "$base/bgrt/bgrt.plymouth" framework.plymouth \
      --replace-fail "ImageDir=$base//spinner" "ImageDir=$dir" \
      --replace-fail 'DialogClearsFirmwareBackground=true' 'DialogClearsFirmwareBackground=false' \
      --replace-fail 'DialogVerticalAlignment=.382' 'DialogVerticalAlignment=.60'

    # Plymouth draws lock.png and entry.png side by side.
    magick -size 360x42 xc:none \
      -fill '#1e1e2e' -stroke '#b49ade' -strokewidth 2 \
      -draw 'roundrectangle 1,1 358,40 11,11' \
      -fill none -stroke '#e3dcf6' -draw 'arc 18,12 28,24 180,360' \
      -fill '#e3dcf6' -stroke none -draw 'roundrectangle 15,19 31,30 3,3' \
      -fill '#1e1e2e' -draw 'circle 23,24 23,26' \
      -depth 8 PNG32:field.png
    magick field.png -crop 42x42+0+0 +repage PNG32:lock.png
    magick field.png -crop 318x42+42+0 +repage PNG32:entry.png
    rm field.png
  '';
in
{
  boot.plymouth = {
    enable = true;
    theme = "framework";
    themePackages = [ theme ];
  };
}
