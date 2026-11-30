{ inputs, ... }:

_final: prev: {
  inherit (inputs.roj.packages.${prev.stdenv.hostPlatform.system})
    roj-crawler
    roj-label
    roj-web
    roj-spa-public
    roj-spa-private
    roj-bridge
    ;
}
