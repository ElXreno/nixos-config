_:

_final: prev:
prev.lib.optionalAttrs (prev.config.cudaSupport or false) {
  opencv4 = prev.opencv4.override { enableCuda = false; };
}
