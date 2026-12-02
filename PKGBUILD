# Maintainer: Xavier B
pkgbase=reef
pkgname=reef
pkgver=0.3.0
pkgrel=1
arch=('x86_64' 'aarch64')
url="https://github.com/ZStud/reef"
license=('MIT')
makedepends=('cargo')
source=("$pkgbase-$pkgver.tar.gz::https://github.com/ZStud/reef/archive/v$pkgver.tar.gz")
sha256sums=('316607217c85ca173cf3e3ce8a8a64978421d1f813e922f243673d587530acdf')

prepare() {
    cd "$pkgbase-$pkgver"
    export RUSTUP_TOOLCHAIN=stable
    cargo fetch --locked --target "$(rustc -vV | sed -n 's/host: //p')"
}

build() {
    cd "$pkgbase-$pkgver"
    export RUSTUP_TOOLCHAIN=stable
    export CARGO_TARGET_DIR=target
    cargo build --frozen --release
}

package() {
    pkgdesc="Bash compatibility layer for fish shell — paste bash, it just works"
    depends=('fish>=4.0' 'bash')

    cd "$pkgbase-$pkgver"

    # Binary
    install -Dm755 target/release/reef "$pkgdir/usr/bin/reef"

    # Core fish functions → vendor_functions.d (auto-loaded by fish)
    install -Dm644 fish/functions/export.fish "$pkgdir/usr/share/fish/vendor_functions.d/export.fish"
    install -Dm644 fish/functions/unset.fish "$pkgdir/usr/share/fish/vendor_functions.d/unset.fish"
    install -Dm644 fish/functions/declare.fish "$pkgdir/usr/share/fish/vendor_functions.d/declare.fish"
    install -Dm644 fish/functions/local.fish "$pkgdir/usr/share/fish/vendor_functions.d/local.fish"
    install -Dm644 fish/functions/readonly.fish "$pkgdir/usr/share/fish/vendor_functions.d/readonly.fish"
    install -Dm644 fish/functions/shopt.fish "$pkgdir/usr/share/fish/vendor_functions.d/shopt.fish"
    install -Dm644 fish/functions/fish_command_not_found.fish "$pkgdir/usr/share/fish/vendor_functions.d/fish_command_not_found.fish"

    # conf.d (auto-loaded on fish startup)
    install -Dm644 fish/conf.d/reef.fish "$pkgdir/usr/share/fish/vendor_conf.d/reef.fish"

    # License
    install -Dm644 LICENSE "$pkgdir/usr/share/licenses/reef/LICENSE"
}
