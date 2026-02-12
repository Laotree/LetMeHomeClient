# LetMeHome Client

NAS 端客户端，通过 Cloudflare Tunnel 实现远程访问家中 NAS。

配合 [LetMeHome](https://hi.unilake.dpdns.org) 服务平台使用。

## 架构

**管控流量**：客户端通过服务平台注册、获取 Tunnel Token，建立隧道。

```
┌─────────────┐     ┌─────────────────┐     ┌──────────────────────┐
│   客户端     │────▶│    服务平台       │────▶│   Cloudflare Tunnel  │
│  (本项目)   │◀────│  (API Server)    │◀────│                      │
└─────────────┘     └─────────────────┘     └──────────────────────┘
```

**业务流量**：从公网访问家中 NAS 的实际数据走线，不经过服务平台。

```
┌──────────┐     ┌───────────────────┐     ┌──────────────┐     ┌─────────┐
│  用户设备  │────▶│  Cloudflare Edge  │────▶│ cloudflared  │────▶│   NAS   │
│ (浏览器)  │◀────│  (公网边缘节点)    │◀────│ (家庭网络内)  │◀────│ (本地)  │
└──────────┘     └───────────────────┘     └──────────────┘     └─────────┘
   公网            subdomain.domain.com       Tunnel 出口          局域网服务
                   TLS 终结 & 路由             反向代理到 NAS_URL
```

## 快速开始

### Docker 方式

1. 配置环境变量：

```bash
cp .env.example .env
# 编辑 .env，填入服务平台地址、邀请码和 NAS 地址
```

2. 启动客户端：

```bash
docker compose up -d
```

客户端首次启动会使用邀请码注册，并将 tunnel token 持久化到 Docker volume。后续重启会跳过注册，直接使用已保存的 token 启动隧道。

### 非 Docker 方式

依赖：`curl`、`jq`

```bash
bash client.sh register \
  --server http://your-server:8000 \
  --invite-code YOUR_CODE \
  --nas-url http://192.168.1.100:5000
```

其他命令：

```bash
bash client.sh status      # 查看状态
bash client.sh stop        # 停止隧道
bash client.sh uninstall   # 卸载客户端
```

## 环境变量

| 变量名 | 说明 |
|--------|------|
| `SERVER_URL` | 服务平台地址 |
| `INVITE_CODE` | 邀请码（首次注册时必填，之后可留空） |
| `NAS_URL` | NAS 本地访问地址（首次注册时必填） |
| `SUBDOMAIN` | 自定义子域名前缀（可选） |
