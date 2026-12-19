FROM node:20-alpine
WORKDIR /app
ENV TZ=Asia/Shanghai PORT=8788 DATA_DIR=/app/data
COPY server.js ./
COPY public ./public
VOLUME ["/app/data"]
EXPOSE 8788
CMD ["node", "/app/server.js"]
