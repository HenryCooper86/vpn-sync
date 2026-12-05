# The vpn-sync command (not the Mac app) for a tap: HenryCooper86/homebrew-vpn-sync.
# packaging/homebrew/update-formula.sh puts a new version and checksum in.
class VpnSync < Formula
  desc "Manage OpenVPN, WireGuard and Reality VPN servers from the Mac"
  homepage "https://github.com/HenryCooper86/vpn-sync"
  url "https://github.com/HenryCooper86/vpn-sync/archive/refs/tags/v1.5.0.tar.gz"
  sha256 "52d27786a83389387b59ec2620ef402b4d27ca4b011b018cad4f687c309901f9"
  license "MIT"

  depends_on :macos

  def install
    # the command looks for the server tools it uploads in VPN_SYNC_BUNDLE: a small wrapper says where they
    # are (by the link that stays the same when brew upgrades), so nothing is put in ~/.local
    libexec.install "server"
    chmod 0755, libexec/"server/install.sh"
    chmod 0755, Dir[libexec/"server/bin/*"]
    chmod 0755, Dir[libexec/"server/lib/*.exp"]
    (libexec/"bin").install "vpn-sync"
    (bin/"vpn-sync").write_env_script libexec/"bin/vpn-sync", VPN_SYNC_BUNDLE: opt_libexec/"server"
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
