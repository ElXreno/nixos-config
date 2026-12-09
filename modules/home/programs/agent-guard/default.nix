{
  programs.agent-guard = {
    protectedRepos = [ "github.com/ElXreno/nixos-config" ];
    deniedWrites =
      map
        (path: {
          inherit path;
          reason = "dropping caches or compacting memory is never done without asking, the patched ZFS ARC gives memory back on demand; work out how much memory is needed, tell the owner and wait.";
        })
        [
          "/proc/sys/vm/drop_caches"
          "/proc/sys/vm/compact_memory"
        ];
  };
}
