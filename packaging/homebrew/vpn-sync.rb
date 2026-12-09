# The vpn-sync command (not the Mac app) for a tap: HenryCooper86/homebrew-vpn-sync.
# packaging/homebrew/update-formula.sh puts a new version and checksum in.
class VpnSync < Formula
  desc "Manage OpenVPN, WireGuard and Reality VPN servers from macOS and Linux"
  homepage "https://github.com/HenryCooper86/vpn-sync"
  url "https://github.com/HenryCooper86/vpn-sync/archive/refs/tags/v1.9.2.tar.gz"
  sha256 "e5a817a53158de426b3fed622605acd2338a373969b042bbc3972b2c8ee4e4d7"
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
