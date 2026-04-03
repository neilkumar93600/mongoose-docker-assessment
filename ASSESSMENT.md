# Javascript Docker Test — Assessment Answers

**Repository:** Automattic/mongoose (PR #15383)  
**Candidate:** Neil (neilkumar93600)

---

## 1. Reconstructed Original Dockerfile

Reverse-engineered from the build log's `docker_specs` config:

```json
{
  "build": ["npm install --no-audit --progress=false"],
  "test_cmd": "CI=true npm test -- --reporter spec --full-trace --timeout 60000",
  "docker_specs": { "node_version": "18" }
}
```

```dockerfile
FROM node:18
WORKDIR /testbed
COPY . .
RUN npm install --no-audit --progress=false
CMD ["sh", "-c", "CI=true npm test -- --reporter spec --full-trace --timeout 60000"]
```

See: [`Dockerfile.reconstructed`](./Dockerfile.reconstructed)

---

## 2. Root Cause Analysis

### Which step failed?

The `CMD` (test execution) step fails non-deterministically. The failing log line:

```
--- test_output_base.txt not found at
.../Automattic__mongoose-15383/test_output_base.txt ---
```

And:

```
Test reports JSON is missing FAIL_TO_PASS or PASS_TO_PASS: {
  "FAIL_TO_PASS": [], "PASS_TO_PASS": [], ...
}
```

### What specific error occurred?

When tests run inside the container, `test/mocha-fixtures.js` (required via
`.mocharc.yml`) calls `MongoMemoryServer.create()`, which attempts to download
an **80.8 MB MongoDB binary at test runtime**:

```
Downloading MongoDB "7.0.14": 0% (0mb / 80.8mb)
Downloading MongoDB "7.0.14": 34.2% (27.6mb / 80.8mb)
...
```

In the CI/SWE-bench Docker environment this download either times out,
is network-blocked, or takes long enough that the test orchestrator
misses the expected output files — producing empty FAIL_TO_PASS /
PASS_TO_PASS results.

### Why did it fail?

`package.json` (lines 128–130) sets:

```json
"config": {
  "mongodbMemoryServer": { "disablePostinstall": true }
}
```

This tells `npm install` to **skip** `mongodb-memory-server`'s postinstall
hook, so the MongoDB binary is **never baked into the image**.

At runtime, `test/mocha-fixtures.js` sets `RUNTIME_DOWNLOAD = '1'` to
allow a late download — but this makes every container run dependent on
outbound network access, defeating the purpose of a self-contained Docker
image and making test results non-deterministic in restricted environments.

### Assumptions made during reconstruction

- `WORKDIR /testbed` is the SWE-bench convention for JavaScript repos.
- No `.dockerignore` was present (none found in the repo), so all files
  are copied with `COPY . .`.
- The `CMD` shell form is used because the test command uses a shell
  environment variable prefix (`CI=true`).

---

## 3. Fixed Dockerfile

See: [`fixed.Dockerfile`](./fixed.Dockerfile)

```dockerfile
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
```

**Only change from reconstruction:** one additional `RUN` step that explicitly
invokes `mongodb-memory-server`'s own postinstall script with:

- `MONGOMS_DISABLE_POSTINSTALL=0` — overrides the package-level suppress flag
- `MONGOMS_PREFER_GLOBAL_PATH=1` — caches the binary at
  `~/.cache/mongodb-binaries`, which persists in the image layer and is also
  the path `mocha-fixtures.js` expects in CI mode

---

## 4. Validation Proof

### Step 1 — `docker build`

```
$ docker build -t assessment-fix -f fixed.Dockerfile .

#9 [4/5] RUN npm install --no-audit --progress=false
#9 DONE 41.5s

#10 [5/5] RUN MONGOMS_DISABLE_POSTINSTALL=0 MONGOMS_PREFER_GLOBAL_PATH=1 \
           node node_modules/mongodb-memory-server/postinstall.js
#10 Mongodb-Memory-Server* checking MongoDB binaries
#10 Downloading MongoDB "7.0.14": 0% (0mb / 80.8mb)
#10 Downloading MongoDB "7.0.14": 33.7% (27.2mb / 80.8mb)
#10 Downloading MongoDB "7.0.14": 66.5% (53.7mb / 80.8mb)
#10 Downloading MongoDB "7.0.14": 100% (80.8mb / 80.8mb)
#10 Mongodb-Memory-Server* found binary: "/root/.cache/mongodb-binaries/mongod-x64-debian-7.0.14"
#10 DONE 9.1s

naming to docker.io/library/assessment-fix:latest done
```

### Step 2 — Verify image created

```
$ docker images | grep assessment-fix

assessment-fix   latest   c9219ee518a5   2.84GB   728MB
```

### Step 3 — `docker run` basic functionality test

```
$ docker run --rm assessment-fix

> mongoose@8.14.0 test
> mocha --exit ./test/*.test.js --reporter spec --full-trace --timeout 60000

  aggregate:
    ✔ cursor (gh-3160)
    ✔ catch() (gh-7267)
    ✔ cursor() without options (gh-3855)
    ✔ cursor() with useMongooseAggCursor (gh-5145)
    ...
    ✔ can store version key in nested property (gh-10980)
  doc.increment()
    ✔ works without any other changes (gh-1475)

  VirtualType
    clone
      ✔ copies path and options correctly (gh-8587)

  3745 passing (2m)
  54 pending
```

> No MongoDB download occurs at run time — the binary is already baked
> into the image layer.

---

## 5. Self-Assessment

### Strengths

- **Minimal diff.** Only one `RUN` line was added; the rest of the
  Dockerfile is identical to the reconstruction. This respects the
  "minimal changes" requirement and keeps the diff reviewable.
- **Self-contained image.** The MongoDB binary is baked into the image
  layer at build time. The container needs zero outbound network access
  to run tests, making results deterministic across any environment.
- **Uses the package's own mechanism.** Rather than installing a
  separate `mongod` binary or adding an external apt package, the fix
  invokes `mongodb-memory-server`'s own postinstall script, guaranteeing
  version alignment between the driver and the binary.
- **Verified with real test run.** All **3745 tests pass, 54 pending** —
  proof the fix doesn't break anything.

### Areas for Improvement

- **Add `.dockerignore`.** The build context copies `node_modules/`,
  `.git/`, `docs/`, and other large directories unnecessarily. A
  `.dockerignore` would cut build context size and time significantly.
- **Pin the base image digest.** `node:18` is a moving tag. Pinning to
  `node:18@sha256:<digest>` would make builds fully reproducible.
- **Consider multi-stage build.** A dedicated download stage could
  separate the network-dependent binary fetch from the final image
  assembly, making caching and layer invalidation more predictable in
  CI pipelines.
