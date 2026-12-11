# ImageBuilder's lib with the package feed hashes from feed-hashes.json, because
# OpenWrt republishes the feeds in place and ImageBuilder's own hashes go stale.
{ openwrt-imagebuilder, lib }:
let
  hashes = lib.importJSON ./feed-hashes.json;
  rehash =
    file: file // { hash = hashes.${file.url} or (throw "No hash for ${file.url}, run update.sh"); };
in
openwrt-imagebuilder.lib.extend (
  _: prev: {
    getCachedRelease =
      release: cachePath:
      let
        cached = prev.getCachedRelease release cachePath;
      in
      cached
      // {
        targets = lib.mapAttrs (
          _:
          lib.mapAttrs (
            _: target:
            target
            // {
              feeds = {
                sha256sums = rehash target.feeds.sha256sums;
                feeds = lib.mapAttrs (_: feed: feed // { sourceInfo = rehash feed.sourceInfo; }) target.feeds.feeds;
              };
            }
          )
        ) cached.targets;
      };
  }
)
