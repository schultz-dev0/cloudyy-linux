# The desktop mounts Arch's @home as /home, so both systems run on the same home. Arch's dotfiles, the
# repo links deploy-dotfiles.sh made and the units in ~/.config/systemd/user serve NixOS unchanged, and
# nothing here writes into ~ (no Home Manager on this host). What NixOS adds lives in /etc.
{ pkgs, ... }:
{
  # Arch's units and scripts call /usr/bin/qs, /usr/bin/python3, #!/bin/bash, ...: envfs resolves
  # /usr/bin and /bin to whatever NixOS has installed. nix-ld runs binaries built on Arch
  # (~/.local/bin, ~/.cargo/bin, venvs, the GigaChat llama.cpp build).
  services.envfs.enable = true;
  programs.nix-ld.enable = true;

  # Same login as Arch: zsh, ~/.zshenv -> the repo .zshrc (oh-my-zsh, starship, uwsm autostart on tty1).
  users.users.schultz.shell = pkgs.zsh;
  environment.systemPackages = [ pkgs.starship ];

  # Arch enables these by name in ~/.config/systemd/user/*.wants; NixOS has to ship the unit files.
  systemd.packages = [ pkgs.syncthing pkgs.hyprpolkitagent ];
  # Arch's openssh socket: the .zshrc and garden-sync units use %t/ssh-agent.socket.
  systemd.user.sockets.ssh-agent = {
    description = "Socket for the OpenSSH key agent";
    unitConfig.ConditionEnvironment = "!SSH_AGENT_PID";
    socketConfig = { ListenStream = "%t/ssh-agent.socket"; RemoveOnStop = true; };
    wantedBy = [ "sockets.target" ];
  };
  systemd.user.services.ssh-agent = {
    description = "OpenSSH key agent";
    unitConfig.ConditionEnvironment = "!SSH_AGENT_PID";
    requires = [ "ssh-agent.socket" ];
    serviceConfig = { ExecStart = "${pkgs.openssh}/bin/ssh-agent -D"; SuccessExitStatus = 2; };
  };
}
