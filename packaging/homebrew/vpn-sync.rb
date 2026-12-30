# The vpn-sync command (not the Mac app) for a tap: HenryCooper86/homebrew-vpn-sync.
# packaging/homebrew/update-formula.sh puts a new version and checksum in.
class VpnSync < Formula
  desc "Manage OpenVPN, WireGuard and Reality VPN servers from macOS and Linux"
  homepage "https://github.com/HenryCooper86/vpn-sync"
  url "https://github.com/HenryCooper86/vpn-sync/archive/refs/tags/v1.23.0.tar.gz"
  sha256 "883c085c41850f55ca037dc22c61fee001732f5e0133af43f6f7c4bbc999049c"
  license "MIT"

  def install
    # the command looks for the server tools it uploads in VPN_SYNC_BUNDLE: a small wrapper says where they
    # are (by the link that stays the same when brew upgrades), so nothing is put in ~/.local
    libexec.install "server"
    chmod 0755, libexec/"server/install.sh"
    chmod 0755, Dir[libexec/"server/bin/*"]
    chmod 0755, Dir[libexec/"server/lib/*.exp"]
    (libexec/"bin").install "vpn-sync"
    (bin/"vpn-sync").write_env_script libexec/"bin/vpn-sync", VPN_SYNC_BUNDLE: opt_libexec/"server"
    generate_completions_from_executable(bin/"vpn-sync", "completion", shells: [:bash])
    # zsh loads the file as the function, so it ends by calling what it defines
    zsh = Utils.safe_popen_read(bin/"vpn-sync", "completion", "zsh")
    (zsh_completion/"_vpn-sync").write "#{zsh}_vpn_sync \"$@\"\n"
  end

  def caveats
    <<~EOS
      This is the command only. The apps (Mac, Android, Android TV, Windows, Linux) are a separate download:
        https://vpnsync.bionicloud.net/download/
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/vpn-sync version")
  end
end
