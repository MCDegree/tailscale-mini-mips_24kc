#
# tailscale-mini: low-RAM Tailscale for small OpenWrt routers.
#
# Packages a PREBUILT squashfs image (scripts/build-binary.sh +
# scripts/make-image.sh), so no golang-package.mk and no Go inside the SDK.
# scripts/build-package.sh copies this directory into an OpenWrt SDK, puts
# the image at ./image/tailscale.sqsh and runs
#   TSMINI_VERSION=<x.y.z> TSMINI_RELEASE=<n> \
#     make package/tailscale-mini/compile NO_DEPS=1
# The package is arch-dependent (PKGARCH defaults to the SDK's ARCH_PACKAGES,
# e.g. mips_24kc) because the image holds a native binary.
#
# Package metadata (PROVIDES, conffiles, ...) modelled on
# GuNanOvO/openwrt-tailscale's package/tailscale/Makefile
# (https://github.com/GuNanOvO/openwrt-tailscale, BSD-3-Clause).
#
# This is free software, licensed under the BSD 3-Clause License.
#

include $(TOPDIR)/rules.mk

PKG_NAME:=tailscale-mini
PKG_VERSION:=$(or $(TSMINI_VERSION),0.0.0)
PKG_RELEASE:=$(or $(TSMINI_RELEASE),1)

PKG_MAINTAINER:=tailscale-mini maintainers
PKG_LICENSE:=BSD-3-Clause
PKG_LICENSE_FILES:=LICENSE
PKG_CPE_ID:=cpe:/a:tailscale:tailscale

TSMINI_IMAGE:=$(CURDIR)/image/tailscale.sqsh

include $(INCLUDE_DIR)/package.mk

define Package/tailscale-mini
  SECTION:=net
  CATEGORY:=Network
  SUBMENU:=VPN
  TITLE:=Tailscale, feature-trimmed, run from a loop-mounted squashfs image
  URL:=https://github.com/tailscale/tailscale
  DEPENDS:=+kmod-tun +kmod-loop +ca-bundle
  # Virtual ("@") provides: satisfy dependencies on tailscale (e.g.
  # luci-app-tailscale) without hijacking `apk add tailscale`. A versioned
  # provide would make apk pick tailscale-mini for `apk add tailscale` whenever
  # our version is higher than the official package's. Mutual exclusion with
  # the official package comes from the shared paths (/usr/sbin/tailscaled,
  # /etc/init.d/tailscale); CONFLICTS is only honoured for ipk builds.
  PROVIDES:=@tailscale @tailscaled
  CONFLICTS:=tailscale
endef

define Package/tailscale-mini/description
  Official Tailscale release built with unneeded features omitted, shipped
  as a squashfs-xz image that is loop-mounted read-only at runtime. The
  binary is demand-paged from the image (shared, evictable page cache), so
  daemon and CLI need far less RAM than a UPX-packed binary.
endef

define Package/tailscale-mini/conffiles
/etc/config/tailscale
/etc/tailscale/
endef

# Maintainer scripts. The SDK wraps them for apk as:
#   pre-install / pre-upgrade   <- preinst (pre-upgrade exports PKG_UPGRADE=1)
#   post-install / post-upgrade <- default_postinst + postinst
#                                  (post-upgrade exports PKG_UPGRADE=1)
#   pre-deinstall               <- default_prerm + prerm (removal only)
# default_postinst runs uci-defaults and enables + starts the init script;
# default_prerm stops + disables it. The real work lives in the package's own
# /usr/libexec/tailscale-mini/pkg-hook. Everything is skipped for offline
# roots (IPKG_INSTROOT set, e.g. image builder). In preinst the hook is the
# one of the version being replaced (absent on a fresh install).
define Package/tailscale-mini/preinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
[ "$${PKG_UPGRADE}" = 1 ] && [ -x /usr/libexec/tailscale-mini/pkg-hook ] &&
	/usr/libexec/tailscale-mini/pkg-hook pre-upgrade
exit 0
endef

define Package/tailscale-mini/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
[ "$${PKG_UPGRADE}" = 1 ] && /usr/libexec/tailscale-mini/pkg-hook post-upgrade
exit 0
endef

define Package/tailscale-mini/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
/usr/libexec/tailscale-mini/pkg-hook pre-deinstall
exit 0
endef

# Nothing to fetch or compile: the image is built outside the SDK.
define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
	[ -f "$(TSMINI_IMAGE)" ] || { echo "missing $(TSMINI_IMAGE)" >&2; exit 1; }
endef

define Build/Configure
endef

define Build/Compile
endef

# Router paths: see files/INSTALL-PATHS.txt.
define Package/tailscale-mini/install
	$(INSTALL_DIR) $(1)/usr/lib/tailscale-mini
	$(INSTALL_DATA) $(TSMINI_IMAGE) $(1)/usr/lib/tailscale-mini/tailscale.sqsh
	$(INSTALL_DIR) $(1)/usr/sbin
	$(INSTALL_BIN) ./files/tailscaled.wrapper $(1)/usr/sbin/tailscaled
	$(INSTALL_BIN) ./files/tailscale.wrapper $(1)/usr/sbin/tailscale
	$(INSTALL_BIN) ./files/tailscale-mini-update $(1)/usr/sbin/tailscale-mini-update
	$(INSTALL_DIR) $(1)/usr/libexec/tailscale-mini
	$(INSTALL_BIN) ./files/tailscale-mini-mount $(1)/usr/libexec/tailscale-mini/mount
	$(INSTALL_BIN) ./files/tailscale-mini-pkg-hook $(1)/usr/libexec/tailscale-mini/pkg-hook
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/tailscale.init $(1)/etc/init.d/tailscale
	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) ./files/tailscale.conf $(1)/etc/config/tailscale
	$(INSTALL_DIR) $(1)/etc/uci-defaults
	$(INSTALL_BIN) ./files/tailscale-mini.uci-defaults $(1)/etc/uci-defaults/99-tailscale-mini
	$(INSTALL_DIR) $(1)/lib/upgrade/keep.d
	$(INSTALL_DATA) ./files/tailscale-mini.keep $(1)/lib/upgrade/keep.d/tailscale-mini
endef

$(eval $(call BuildPackage,tailscale-mini))
