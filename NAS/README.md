# 橙月档期管理 · 绿联 NAS (Docker) 部署包

零外部依赖（纯 Node.js 20），上传到绿联 NAS 后 1 分钟即可启动。

## 绿联 DXP4800（UGOS Pro）部署步骤

1. 在绿联 **文件管理** 中，把整个 `OrangeMoonNAS` 文件夹上传到 `docker/orangemoon`（保证 `docker/orangemoon/docker-compose.yml`、`server.js`、`public/`、`data/` 在该目录下）。
2. 打开绿联 **Docker** → 左侧点击 **项目** → 点击右上角 **创建**。
3. 填写项目名称：`orangemoon`。
4. 存放路径选择刚刚上传的目录：`docker/orangemoon`（绿联会自动读取里面的 `docker-compose.yml`）。
5. 点击 **立即部署**，等待拉取 `node:20-alpine` 镜像并启动完成。
6. 浏览器访问：`http://你的NAS内网IP:8788`
   - 首次打开会提示创建 **主账号（管理员）姓名与密码**。
   - 登录后进入 **管理** 页，填好腾讯文档链接与凭证即可同步。
   - iPhone 用 Safari 打开后点「分享 → 添加到主屏幕」，即可像原生 App 一样使用。

## 以后如何升级

只需把更新后的 `server.js` 或 `public/` 覆盖进 `docker/orangemoon`，在绿联 Docker 里 **重启** `orangemoon-schedule` 容器即可，`data/db.json` 中的账号与配置不会丢失。
