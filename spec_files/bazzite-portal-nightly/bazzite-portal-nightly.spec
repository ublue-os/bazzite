%global appname bazzite-portal
%global appid io.github.Xarishark.bazzite_portal
%global _empty_manifest_terminate_build 0

Name:           bazzite-portal-nightly
Version:        0.9.5
Release:        1%{?dist}
Summary:        Bazzite Portal is a tabbed frontend for curated script execution, with a focus on distro specific QOL shortcuts
URL:            https://github.com/Xarishark/bazzite-portal
License:        GPL-3.0-only AND LGPL-3.0-only AND LGPL-3.0-or-later AND Apache-2.0 AND CC0-1.0 AND ISC AND MIT AND BSD-3-Clause
Source0:        %{url}/archive/refs/tags/v%{version}.tar.gz
BuildArch:      noarch

BuildRequires:  python3 >= 3.11
BuildRequires:  desktop-file-utils
BuildRequires:  gettext
BuildRequires:  appstream
BuildRequires:  systemd-rpm-macros
Requires:       python3 >= 3.11
Requires:       python3-gobject >= 3.42
Requires:       python3-pyyaml >= 6
Requires:       gobject-introspection
Requires:       gtk4 >= 4.10
Requires:       libadwaita >= 1.4
Requires:       SDL3 >= 3.2
Requires:       uupd >= 1.5.2
Requires:       polkit
Provides:       %{appname} = %{version}-%{release}
Obsoletes:      %{appname} < %{version}-%{release}

%description
%{summary}.

%prep
%autosetup -n %{appname}-%{version}

%build
python3 packaging/translations.py build

%install
mkdir -p %{buildroot}%{_datadir}/%{appname}
cp -a bazzite_portal %{buildroot}%{_datadir}/%{appname}/
find %{buildroot}%{_datadir}/%{appname} -type d -name __pycache__ -prune -exec rm -rf {} +
find %{buildroot}%{_datadir}/%{appname} -type f -name '*.py[co]' -delete
find %{buildroot}%{_datadir}/%{appname} -type d -exec chmod 755 {} +
find %{buildroot}%{_datadir}/%{appname} -type f -exec chmod 644 {} +
install -m 644 pyproject.toml %{buildroot}%{_datadir}/%{appname}/pyproject.toml
install -Dm755 packaging/bazzite-portal %{buildroot}%{_bindir}/bazzite-portal
install -Dm755 packaging/bazzite-portal-maintenance %{buildroot}%{_libexecdir}/bazzite-portal-maintenance
install -Dm644 build/packaging/%{appid}.desktop %{buildroot}%{_datadir}/applications/%{appid}.desktop
install -Dm644 build/packaging/%{appid}.metainfo.xml %{buildroot}%{_datadir}/metainfo/%{appid}.metainfo.xml
install -Dm644 bazzite_portal/assets/indicator/bazzite-portal.svg %{buildroot}%{_datadir}/icons/hicolor/scalable/apps/%{appid}.svg
install -Dm644 packaging/%{appid}.service %{buildroot}%{_datadir}/dbus-1/services/%{appid}.service
install -Dm644 build/packaging/bazzite-portal-agent.desktop %{buildroot}%{_sysconfdir}/xdg/autostart/bazzite-portal-agent.desktop
install -Dm644 packaging/bazzite-portal-agent.service %{buildroot}%{_userunitdir}/bazzite-portal-agent.service
install -Dm644 'packaging/bazzite-portal-maintenance@.service' '%{buildroot}%{_unitdir}/bazzite-portal-maintenance@.service'
install -Dm644 packaging/50-bazzite-portal.rules %{buildroot}%{_datadir}/polkit-1/rules.d/50-bazzite-portal.rules
install -Dm755 packaging/bazzite-portal-uupd-flatpak %{buildroot}%{_libexecdir}/bazzite-portal-uupd-flatpak
install -Dm755 packaging/bazzite-portal-uupd-brew %{buildroot}%{_libexecdir}/bazzite-portal-uupd-brew

mkdir -p %{buildroot}%{_datadir}/locale
cp -a build/locale/. %{buildroot}%{_datadir}/locale/
if [ -n "$(find build/locale -name '*.mo' -print -quit)" ]; then
    %find_lang %{appname}
else
    touch %{appname}.lang
fi

%check
python3 -m compileall -q bazzite_portal
desktop-file-validate %{buildroot}%{_datadir}/applications/%{appid}.desktop
desktop-file-validate %{buildroot}%{_sysconfdir}/xdg/autostart/bazzite-portal-agent.desktop
appstreamcli validate --no-net %{buildroot}%{_datadir}/metainfo/%{appid}.metainfo.xml

%post
%systemd_post bazzite-portal-maintenance@.service
%systemd_user_post bazzite-portal-agent.service

%preun
%systemd_preun bazzite-portal-maintenance@.service
%systemd_user_preun bazzite-portal-agent.service

%postun
%systemd_postun bazzite-portal-maintenance@.service
%systemd_user_postun bazzite-portal-agent.service

%files -f %{appname}.lang
%license LICENSE LICENSES NOTICE.md
%doc README.md
%{_bindir}/bazzite-portal
%dir %{_datadir}/%{appname}
%{_datadir}/%{appname}/bazzite_portal/
%{_datadir}/%{appname}/pyproject.toml
%{_libexecdir}/bazzite-portal-maintenance
%{_datadir}/applications/%{appid}.desktop
%{_datadir}/metainfo/%{appid}.metainfo.xml
%{_datadir}/icons/hicolor/scalable/apps/%{appid}.svg
%{_datadir}/dbus-1/services/%{appid}.service
%config(noreplace) %{_sysconfdir}/xdg/autostart/bazzite-portal-agent.desktop
%{_userunitdir}/bazzite-portal-agent.service
%{_unitdir}/bazzite-portal-maintenance@.service
%{_datadir}/polkit-1/rules.d/50-bazzite-portal.rules
%{_libexecdir}/bazzite-portal-uupd-flatpak
%{_libexecdir}/bazzite-portal-uupd-brew

%changelog
* Sun Dec 13 2026 Kyle Gospodnetich <me@kylegospodnetich> - 0.9.5-1
- Package Bazzite Portal 0.9.5.
