{ lib, pkgs }:
pkgs.writeShellScriptBin "sweep-ledger" ''
  exec ${lib.getExe pkgs.python3} ${./skills/exhaustive-sweep/ledger.py} "$@"
''
