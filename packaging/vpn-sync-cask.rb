cask "vpn-sync" do
  version "1.9.10"
  sha256 :no_check

  url "https://github.com/HenryCooper86/vpn-sync/releases/download/v#{version}/VPN-Sync-#{version}.dmg"
  name "VPN Sync"
  desc "Manage self-hosted OpenVPN, WireGuard, Reality, and add-on VPN servers"
  homepage "https://github.com/HenryCooper86/vpn-sync"

  depends_on macos: ">= :sonoma"

  app "VPN Sync.app"

  zap trash: [
    "~/Library/Preferences/local.vpn-sync.plist",
    "~/Library/Caches/local.vpn-sync",
  ]
end
