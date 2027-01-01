FROM steamcmd/steamcmd:ubuntu-26@sha256:b45871b107fd4d444fc6cb5e2b328ab9fc9dd1e8d7aa36efdad5b96f267abdf6 AS builder

ARG GE_PROTON_VERSION="11-20"

# Install prerequisites
RUN dpkg --add-architecture i386 \
    && apt-get update \
    && DEBIAN_FRONTEND="noninteractive" apt-get install -y --no-install-recommends \
        curl \
        tar \
        dbus \
        python3 \
        python3-pip \
    && apt autoremove --purge && apt clean \
    && rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*

# Install GE-Proton (without wine-mono and wine-gecko; the server uses neither .NET nor an embedded browser)
RUN curl -sLOJ "https://github.com/GloriousEggroll/proton-ge-custom/releases/download/GE-Proton${GE_PROTON_VERSION}/GE-Proton${GE_PROTON_VERSION}-x86_64.tar.gz" \
    && mkdir -p /tmp/proton \
    && tar -xzf GE-Proton*.tar.gz -C /tmp/proton --strip-components=1 \
    && rm GE-Proton*.* \
    && rm -r /tmp/proton/files/share/wine/mono /tmp/proton/files/share/wine/gecko \
    && rm -f /etc/machine-id \
    && dbus-uuidgen --ensure=/etc/machine-id

# Install the player-query dependency into a separate root, so the final image does not need pip
RUN python3 -m pip install --no-cache-dir --break-system-packages --root /tmp/python-a2s python-a2s==1.4.2


FROM steamcmd/steamcmd:ubuntu-26@sha256:b45871b107fd4d444fc6cb5e2b328ab9fc9dd1e8d7aa36efdad5b96f267abdf6
LABEL maintainer="docker@mornedhels.de"

# Remove pebble (unused service manager of the ubuntu base image, its go stdlib causes CVE findings)
RUN rm -f /usr/bin/pebble

# Install dependencies
RUN dpkg --add-architecture i386 \
    && apt-get update \
    && DEBIAN_FRONTEND="noninteractive" apt-get install -y --no-install-recommends \
        curl \
        supervisor \
        cron \
        rsyslog \
        jq \
        zip \
        python3 \
        libfreetype6 \
        libfreetype6:i386 \
        libvulkan1 \
    && apt autoremove --purge && apt clean \
    && rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*

# Player-query dependency, the import verifies that the python versions of both stages match
COPY --from=builder /tmp/python-a2s/usr/local /usr/local
RUN python3 -c "import a2s"

# MISC
RUN mkdir -p /usr/local/etc /var/log/supervisor /var/run/icarus /usr/local/etc/supervisor/conf.d/ /opt/icarus /home/icarus/.steam/sdk32 /home/icarus/.steam/sdk64 /home/icarus/.config/protonfixes /home/icarus/.cache/protonfixes \
    && groupadd -g "${PGID:-4711}" -o icarus \
    && useradd -g "${PGID:-4711}" -u "${PUID:-4711}" -o --create-home icarus \
    && ln -f /root/.steam/sdk32/steamclient.so /home/icarus/.steam/sdk32/steamclient.so \
    && ln -f /root/.steam/sdk64/steamclient.so /home/icarus/.steam/sdk64/steamclient.so \
    && sed -i '/imklog/s/^/#/' /etc/rsyslog.conf \
    && rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*

COPY --from=builder /tmp/proton /usr/local/bin
COPY --from=builder /etc/machine-id /etc/machine-id

# Work around Valve Wine 11 / GE-Proton 11-20 NtUserCreateWindowEx headless desktop deadlock:
# style_fixup_workarounds() (proton_11.0:5830 / experimental_11.0:5837) checks
# `class_name->Buffer == (LPCWSTR)DESKTOP_CLASS_ATOM` (0x8001), which is dead code in Wine 11
# (user32 resolves 0x8001 to L"#32769" before NtUserCreateWindowEx), causing explorer.exe /desktop
# to call user_driver->pHasWindowManager("steamcompmgr") -> lazy_load_driver() -> recursive
# explorer.exe /desktop deadlock on headless UE4 servers.
# Source: https://github.com/ValveSoftware/wine/blob/proton_11.0/dlls/win32u/window.c#L5830
# Flipping je -> jmp (74 -> eb) skips the SteamOS steamcompmgr workaround loop unconditionally
# on both x86_64 and i386 (version-independent, no rel32 symbol offset required).
# Remove once upstream ValveSoftware/wine replaces the check with is_desktop_class(class_name).
RUN python3 -c '\
p64 = "/usr/local/bin/files/lib/wine/x86_64-unix/win32u.so"; \
d64 = open(p64, "rb").read(); \
old64 = bytes.fromhex("48 8b 85 68 fc ff ff 48 81 78 08 01 80 00 00 74 5e"); \
new64 = bytes.fromhex("48 8b 85 68 fc ff ff 48 81 78 08 01 80 00 00 eb 5e"); \
assert d64.count(old64) == 1, "x86_64 win32u.so pattern mismatch"; \
open(p64, "wb").write(d64.replace(old64, new64, 1)); \
p32 = "/usr/local/bin/files/lib/wine/i386-unix/win32u.so"; \
d32 = open(p32, "rb").read(); \
old32 = bytes.fromhex("8b 85 b8 fc ff ff 81 78 04 01 80 00 00 74 69"); \
new32 = bytes.fromhex("8b 85 b8 fc ff ff 81 78 04 01 80 00 00 eb 69"); \
assert d32.count(old32) == 1, "i386 win32u.so pattern mismatch"; \
open(p32, "wb").write(d32.replace(old32, new32, 1))'

COPY ../supervisord.conf /etc/supervisor/supervisord.conf
COPY --chmod=755 ../scripts/default/* ../scripts/proton/* /usr/local/etc/icarus/

WORKDIR /usr/local/etc/icarus
CMD ["/usr/local/etc/icarus/bootstrap"]
ENTRYPOINT []
