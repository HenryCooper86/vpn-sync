# The vpn-sync command (not the Mac app) for a tap: HenryCooper86/homebrew-vpn-sync.
# packaging/homebrew/update-formula.sh puts a new version and checksum in.
class VpnSync < Formula
  desc "Manage OpenVPN, WireGuard and Reality VPN servers from macOS and Linux"
  homepage "https://github.com/HenryCooper86/vpn-sync"
  url "https://github.com/HenryCooper86/vpn-sync/archive/refs/tags/v1.6.0.tar.gz"
  sha256 "84dd767f39e3b3f514f4aa69b9a90e39232f9fff6fd02d7cadccbbcd8ec4c02e"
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
    (zsh_completion/"_vpn-sync").write("#{Utils.safe_popen_read(bin/"vpn-sync", "completion", "zsh")}_vpn_sync \"$@\"\n")
    (bash_completion/"vpn-sync").write(Utils.safe_popen_read(bin/"vpn-sync", "completion", "bash"))
  end

  def caveats
    <<~EOS
      This is the command only. The Mac app is a separate download:
        https://github.com/HenryCooper86/vpn-sync/releases
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/vpn-sync version")
  end
end
