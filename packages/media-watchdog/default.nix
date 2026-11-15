{
  lib,
  writeShellApplication,
  python3,
  pi-coding-agent,
}:

writeShellApplication {
  name = "media-watchdog";
  # pi only ever asks the model to rephrase a finding the deterministic checks
  # already decided on, so it is a nice-to-have dependency, not a hard one.
  runtimeInputs = [
    python3
    pi-coding-agent
  ];
  text = ''
    exec python3 ${./media_watchdog.py} "$@"
  '';

  meta = {
    description = "Watch the family media stack (NAS arrs + genome qBittorrent) and page over ntfy";
    mainProgram = "media-watchdog";
  };
}
