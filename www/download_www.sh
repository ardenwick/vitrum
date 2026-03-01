#!/bin/bash

set -e;

# 检查依赖
if ! command -v curl &> /dev/null; then
    echo "错误: 未找到 curl 命令，请先安装。"
    exit 1
fi

urldecode() {
  local url_encoded="${1//+/ }"
  printf "%b" "${url_encoded//%/\\x}"
}

# 函数：下载单个 URL
download_url() {(
    cd www
    local url=$1
    
    # 移除 URL 的协议头 (http:// 或 https://)
    local clean_url=${url#*://}
    
    # 提取域名和路径
    # 例如: github.com/user/repo/archive/v1.tar.gz
    # 域名: github.com
    # 路径: /user/repo/archive/v1.tar.gz
    local domain=${clean_url%%/*}
    local path=$(urldecode /${clean_url#*/})

    # 如果 URL 没有路径部分，默认下载 index.html
    if [[ "$domain" == "$path" ]]; then
        path="/index.html"
    fi

    # 计算本地保存的完整路径
    local local_dir="$domain${path%/*}"
    local local_file="$domain$path"

    if [ -f "$local_file" ]; then
        echo "文件已存在：$local_file"
        return 0
    fi

    echo "正在处理: $url"
    echo "保存位置: $local_file"

    # 创建子目录
    mkdir -p "$local_dir"

    # --- wget command ---
    # -c: Continue getting a partially-downloaded file (Resume)
    # --no-check-certificate: Ignore SSL errors (suitable for internal mirror)
    # -O: Specify output file path
    (
        set -x
        wget -c --no-check-certificate "$url" -O "$local_file"
    )

    if [[ $? -eq 0 ]]; then
        echo "成功下载: $local_file"
        echo "-----------------------------------"
    else
        echo "下载失败: $url"
        echo "-----------------------------------"
    fi
)}

# --- 主逻辑 ---

# 检查参数
if [[ $# -eq 0 ]]; then
    echo "用法:"
    echo "  $0 http://example.com/file1.zip http://example.com/file2.zip"
    echo "  $0 -l list.txt"
    exit 1
fi


# 处理 -l 参数
if [[ "$1" == "-l" ]]; then
    if [[ -f "$2" ]]; then
        while IFS= read -r url || [[ -n "$url" ]]; do
            # 跳过空行和注释行
            [[ -z "$url" || "$url" =~ ^# ]] && continue
            download_url "$url"
        done < <(tr -d '\r' < "$2")
    else
        echo "错误: 文件 $2 不存在。"
        exit 1
    fi
else
    # 处理命令行参数
    for url in "$@"; do
        download_url "$url"
    done
fi

echo "所有任务已处理。"
