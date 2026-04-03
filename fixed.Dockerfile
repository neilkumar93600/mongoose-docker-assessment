FROM node:18
WORKDIR /testbed
COPY . .
RUN npm install --no-audit --progress=false
# package.json sets mongodbMemoryServer.disablePostinstall=true which skips the
# automatic binary download during npm install. Pre-download the MongoDB binary
# at build time so tests never need outbound network access at run time.
RUN MONGOMS_DISABLE_POSTINSTALL=0 MONGOMS_PREFER_GLOBAL_PATH=1 \
    node node_modules/mongodb-memory-server/postinstall.js
CMD ["sh", "-c", "CI=true npm test -- --reporter spec --full-trace --timeout 60000"]
