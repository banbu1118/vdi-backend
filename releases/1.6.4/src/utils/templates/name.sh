#!/bin/bash
# Universal Linux hostname setter
# Compatible with Debian / Ubuntu / CentOS / Rocky / AlmaLinux / Alpine

# --- 用户需要修改的部分 ---
NEW_HOSTNAME=#{computername}
# ------------------------

# 必须 root
if [[ $EUID -ne 0 ]]; then
    echo "Please run as root"
    exit 1
fi

# 检查主机名
if [[ -z "$NEW_HOSTNAME" ]]; then
    echo "Hostname cannot be empty"
    exit 1
fi

# 校验主机名格式（RFC 1123）
if [[ ${#NEW_HOSTNAME} -gt 63 || ! "$NEW_HOSTNAME" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?$ ]]; then
    echo "Invalid hostname: $NEW_HOSTNAME"
    exit 1
fi

# 获取当前主机名
OLD_HOSTNAME=$(hostname)

if [[ "$OLD_HOSTNAME" == "$NEW_HOSTNAME" ]]; then
    echo "Hostname is already $NEW_HOSTNAME"
    exit 0
fi

echo "Current hostname: $OLD_HOSTNAME"
echo "New hostname: $NEW_HOSTNAME"

# ==========================================
# 1. 修改当前运行中的主机名
# ==========================================

if command -v hostnamectl >/dev/null 2>&1; then
    if hostnamectl set-hostname "$NEW_HOSTNAME"; then
        :
    else
        echo "hostnamectl failed"
        exit 1
    fi
else
    if ! hostname "$NEW_HOSTNAME"; then
        echo "Failed to set hostname"
        exit 1
    fi
fi

# ==========================================
# 2. 更新 /etc/hostname
# ==========================================

if ! printf '%s\n' "$NEW_HOSTNAME" > /etc/hostname; then
    echo "Failed to update /etc/hostname"
    exit 1
fi

# ==========================================
# 3. 更新 /etc/hosts
# ==========================================

if [[ -f /etc/hosts ]]; then
    if grep -qE '^[[:space:]]*127\.0\.1\.1[[:space:]]' /etc/hosts; then
        sed -i -E "/^[[:space:]]*127\.0\.1\.1[[:space:]]/ {
            s/^([[:space:]]*127\.0\.1\.1[[:space:]]+)[^[:space:]]+/\1$NEW_HOSTNAME/
        }" /etc/hosts
    else
        echo "127.0.1.1 $NEW_HOSTNAME" >> /etc/hosts
    fi
fi

# ==========================================

echo ""
echo "Done."
echo "Old hostname: $OLD_HOSTNAME"
echo "New hostname: $NEW_HOSTNAME"
echo "Reboot is not required."

exit 0
