The installers' icons: VPN Sync's picture (app/logo.png) on a rounded tile, drawn by app/make-icon.swift. From app/:

    swift make-icon.swift --official --tile 512 ../multiplatform/desktopApp/icons/vpn-sync.png
    swift make-icon.swift --official --tile 256 /tmp/vpn-sync-256.png
    sips -s format ico /tmp/vpn-sync-256.png --out ../multiplatform/desktopApp/icons/vpn-sync.ico
    swift make-icon.swift --official --tile 256 ../multiplatform/desktopApp/src/main/resources/vpn-sync-icon.png
