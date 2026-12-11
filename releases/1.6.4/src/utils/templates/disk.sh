#!/bin/bash
set -Eeuo pipefail

# ==========================================
# Debian 自动初始化唯一空白硬盘
# GPT + ext4 + UUID + 开机自动挂载
# 支持桌面文件管理器显示
# 所有本机用户可访问 /data
# 挂载目录：/data
# 静默执行，不安装任何依赖
# 成功返回 0，失败返回非 0
# ==========================================

MOUNT_POINT="/data"
FSTAB="/etc/fstab"

# 全局静默
exec >/dev/null 2>&1

error() {
    exit 1
}

# 必须 root
[[ $EUID -eq 0 ]] || error

# 检查系统已有工具
for cmd in lsblk findmnt sfdisk mkfs.ext4 blkid mount \
           mountpoint awk grep cp date mkdir find udevadm chmod \
           wc tr systemctl df; do
    command -v "$cmd" >/dev/null 2>&1 || error
done

# 检查 fstab
[[ -f "$FSTAB" ]] || error

# 获取系统根目录所在磁盘
ROOT_SOURCE=$(findmnt -nro SOURCE /) || error
ROOT_DISKS=()

if [[ -b "$ROOT_SOURCE" ]]; then
    while read -r dev; do
        [[ -n "$dev" ]] && ROOT_DISKS+=("$dev")
    done < <(
        lsblk -s -nrpo NAME,TYPE "$ROOT_SOURCE" |
        awk '$2 == "disk" {print $1}'
    )
fi

# 判断是否为系统盘
is_root_disk() {
    local disk="$1"
    local root_disk

    for root_disk in "${ROOT_DISKS[@]}"; do
        [[ "$disk" == "$root_disk" ]] && return 0
    done

    return 1
}

# 检查磁盘是否为空白
is_empty_disk() {
    local disk="$1"

    # 必须是整块磁盘
    [[ "$(lsblk -dnro TYPE "$disk")" == "disk" ]] || return 1

    # 排除系统盘
    is_root_disk "$disk" && return 1

    # 必须没有分区或子设备
    [[ "$(lsblk -nrpo NAME "$disk" | wc -l)" -eq 1 ]] || return 1

    # 必须未挂载
    [[ -z "$(lsblk -nrpo MOUNTPOINT "$disk" |
              tr -d '[:space:]')" ]] || return 1

    # 必须可写
    [[ "$(lsblk -dnro RO "$disk")" == "0" ]] || return 1

    # 排除已有磁盘签名
    if command -v wipefs >/dev/null 2>&1; then
        [[ -z "$(wipefs -n "$disk" 2>/dev/null |
                  awk 'NR > 1 {print}')" ]] || return 1
    else
        [[ -z "$(sfdisk --dump "$disk" 2>/dev/null || true)" ]] || return 1
    fi

    # 排除 Swap
    if [[ -r /proc/swaps ]] &&
       grep -Fq "$disk" /proc/swaps; then
        return 1
    fi

    return 0
}

# 自动检测唯一空白磁盘
CANDIDATES=()

while read -r disk type; do
    [[ "$type" == "disk" ]] || continue

    if is_empty_disk "$disk"; then
        CANDIDATES+=("$disk")
    fi

done < <(lsblk -dnpo NAME,TYPE)

# 必须恰好一块
[[ "${#CANDIDATES[@]}" -eq 1 ]] || error

DISK="${CANDIDATES[0]}"

# 检查挂载目录
mkdir -p "$MOUNT_POINT" || error

mountpoint -q "$MOUNT_POINT" && error

# 必须为空目录
[[ -z "$(find "$MOUNT_POINT" -mindepth 1 -maxdepth 1 -print -quit)" ]] || error

# 创建 GPT 分区表及一个完整分区
printf 'label: gpt\n,;\n' | sfdisk "$DISK" || error

# 等待内核识别新分区
udevadm settle || error

# 获取分区
mapfile -t PARTITIONS < <(
    lsblk -lnpo NAME,TYPE "$DISK" |
    awk '$2 == "part" {print $1}'
)

[[ "${#PARTITIONS[@]}" -eq 1 ]] || error

PARTITION="${PARTITIONS[0]}"

# 格式化 ext4
mkfs.ext4 -F "$PARTITION" || error

# 获取 UUID
UUID=$(blkid -s UUID -o value "$PARTITION") || error

[[ -n "$UUID" ]] || error

# 检查 fstab 是否已存在相同 UUID
grep -Eq "^[[:space:]]*UUID=${UUID}[[:space:]]" "$FSTAB" && error

# 检查挂载目录是否已经配置
if awk -v mp="$MOUNT_POINT" '
    $1 !~ /^#/ && $2 == mp { found=1 }
    END { exit !found }
' "$FSTAB"; then
    error
fi

# 备份 fstab
cp -a "$FSTAB" "${FSTAB}.bak.$(date +%Y%m%d%H%M%S)" || error

# 配置开机自动挂载
printf 'UUID=%s %s ext4 defaults,nofail,x-gvfs-show 0 2\n' \
    "$UUID" "$MOUNT_POINT" >> "$FSTAB" || error

# 重新加载 systemd 挂载配置
systemctl daemon-reload || true

# 执行挂载
mount "$MOUNT_POINT" || error

# 验证挂载
mountpoint -q "$MOUNT_POINT" || error

# 设置所有本机用户可访问
chmod 1777 "$MOUNT_POINT" || error

# 成功
exit 0