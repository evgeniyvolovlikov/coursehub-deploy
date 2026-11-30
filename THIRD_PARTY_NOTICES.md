# Third-party notices

The root MIT license applies to original CourseHub deployment scripts and configuration,
not to third-party container images or their contents.

## Upstream images

| Image reference | Main component license | Upstream license information |
| --- | --- | --- |
| `postgres:16-alpine` | PostgreSQL License | https://www.postgresql.org/about/licence/ |
| `redis:7-alpine` | Version-dependent (see below) | https://redis.io/legal/licenses/ |
| `caddy:2-alpine` | Apache-2.0 | https://github.com/caddyserver/caddy/blob/master/LICENSE |
| `node:24-alpine` (application build/runtime) | MIT, with third-party notices | https://github.com/nodejs/node/blob/main/LICENSE |

Redis 7.2 and earlier are BSD-3-Clause; Redis 7.4 through 7.8 use RSALv2 or SSPLv1.
The floating `redis:7-alpine` tag does not establish a fixed licensed version.
Check the resolved version, digest and applicable license before redistribution.
CourseHub uses Redis as a separate application infrastructure service.

Alpine base layers, Node.js dependencies and other installed packages have their own
licenses. See https://pkgs.alpinelinux.org/packages and the license files of the resolved
components.

The Compose file references upstream images. Publishing deployment configuration does
not relicense those images. If publishing built container images, preserve applicable
license and copyright notices and fulfill any required source or redistribution
obligations for the actual image contents. This notice is not an exhaustive image
software bill of materials.
