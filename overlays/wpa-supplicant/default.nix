_:

_final: prev: {
  wpa_supplicant = prev.wpa_supplicant.overrideAttrs (prevAttrs: {
    patches = (prevAttrs.patches or [ ]) ++ [
      (prev.fetchpatch {
        name = "do-not-stall-after-connection-failure.patch";
        url = "https://git.w1.fi/cgit/hostap/patch/?id=e7ded383e082f9e8743bd3b66de88010f6259428";
        hash = "sha256-V/RjDjgwC5HbXdEP4DWED8FHRlaI6b3Tx1A+CBxSVec=";
      })
    ];
  });
}
