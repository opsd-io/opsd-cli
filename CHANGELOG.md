# Changelog

## Unreleased

### Features

- None yet.

### Fixes

- None yet.

### Docs

- None yet.

## [0.6.1](https://github.com/opsd-io/opsd-cli/compare/v0.6.0...v0.6.1) (2027-01-02)


### Bug Fixes

* **ci:** pin current public release workflows ([#417](https://github.com/opsd-io/opsd-cli/issues/417)) ([ad49448](https://github.com/opsd-io/opsd-cli/commit/ad4944891cf5e2d670d9f8249a8683ac28024611))
* **ci:** sync website documentation after manual bundle recovery ([#407](https://github.com/opsd-io/opsd-cli/issues/407)) ([c35d400](https://github.com/opsd-io/opsd-cli/commit/c35d4002f0ec1c155ae49217aaedd7823d766475))

## [0.6.0](https://github.com/opsd-io/opsd-cli/compare/v0.5.1...v0.6.0) (2027-01-01)


### Features

* **cli:** render application workloads with optional HTTPS and GitOps ([#404](https://github.com/opsd-io/opsd-cli/issues/404)) ([54b8c5e](https://github.com/opsd-io/opsd-cli/commit/54b8c5e884fbef73a6932b1007ed7733e59e89cc))
* **cli:** scaffold application workspaces and publish diagram inputs ([#406](https://github.com/opsd-io/opsd-cli/issues/406)) ([d6f2a86](https://github.com/opsd-io/opsd-cli/commit/d6f2a8622210ca5822b4a711e35aa3495a042b7f))


### Bug Fixes

* **cli:** identify exported environment ([#412](https://github.com/opsd-io/opsd-cli/issues/412)) ([7a071c9](https://github.com/opsd-io/opsd-cli/commit/7a071c90cb110db1fa9d9fb7ad948462691f50cb))

## [0.5.1](https://github.com/opsd-io/opsd-cli/compare/v0.5.0...v0.5.1) (2026-12-21)


### Bug Fixes

* **ci:** consolidate release checks in archive qualification ([#397](https://github.com/opsd-io/opsd-cli/issues/397)) ([631c510](https://github.com/opsd-io/opsd-cli/commit/631c510278e2ce258b935345a6ddc98b4cd286d4))
* **ci:** qualify native Quickstarts and both archives before upload ([#395](https://github.com/opsd-io/opsd-cli/issues/395)) ([f88f140](https://github.com/opsd-io/opsd-cli/commit/f88f140759a85b85e3ed3fc60bb7134e662ce96a))
* **ci:** reject stale CLI versions before release integration ([#398](https://github.com/opsd-io/opsd-cli/issues/398)) ([005043f](https://github.com/opsd-io/opsd-cli/commit/005043feb513055a61d453cca155be5e03a0575a))
* **ci:** require website rehearsal before CLI release qualification ([#356](https://github.com/opsd-io/opsd-cli/issues/356)) ([40e6d10](https://github.com/opsd-io/opsd-cli/commit/40e6d10491e006a64cc0f5333f11a30adce115bf))
* **cli:** isolate cached releases by repository and exact ref ([#394](https://github.com/opsd-io/opsd-cli/issues/394)) ([d14aac0](https://github.com/opsd-io/opsd-cli/commit/d14aac01ef2ce02ab3fd7487e0c162cf7b6535fb))
* **cli:** pin rendered Git modules to the locked commit ([#384](https://github.com/opsd-io/opsd-cli/issues/384)) ([e1c4b3d](https://github.com/opsd-io/opsd-cli/commit/e1c4b3d0a6bc3ce5d13825506f75604908b21a2a))
* **cli:** read piped profile regions deterministically ([#387](https://github.com/opsd-io/opsd-cli/issues/387)) ([4947af4](https://github.com/opsd-io/opsd-cli/commit/4947af470a6f963f0fd042b1e91f972c841403cf))
* **cli:** reject ambiguous module locks in manifest comparisons ([#386](https://github.com/opsd-io/opsd-cli/issues/386)) ([b12668f](https://github.com/opsd-io/opsd-cli/commit/b12668fa40614e4caf428e56a1e36fd35aa40d9f))
* **cli:** validate DigitalOcean regions consistently offline ([#390](https://github.com/opsd-io/opsd-cli/issues/390)) ([133d491](https://github.com/opsd-io/opsd-cli/commit/133d49191933ed2990fec337a54ebedaff632b0c))
* **cli:** validate DOKS names and escape generated HCL strings ([#382](https://github.com/opsd-io/opsd-cli/issues/382)) ([113884e](https://github.com/opsd-io/opsd-cli/commit/113884e501f7887f95066f9e65e604a1adbb8633))
* **cli:** validate DOKS subnet pairs independently of Gateway API ([#388](https://github.com/opsd-io/opsd-cli/issues/388)) ([882b096](https://github.com/opsd-io/opsd-cli/commit/882b0960d04ad0d2391de12f3a6b623331acf390))
* **cli:** validate plan flags and explain output-only plans ([#389](https://github.com/opsd-io/opsd-cli/issues/389)) ([931ebf9](https://github.com/opsd-io/opsd-cli/commit/931ebf997a7e2be449ec7b4f175f965e6bb472ce))
* **cli:** verify cached provider checkouts before reading them ([#383](https://github.com/opsd-io/opsd-cli/issues/383)) ([5876d12](https://github.com/opsd-io/opsd-cli/commit/5876d1258cd75d150dae1e2c596d52bc1dd11c23))
* **release:** select the CLI version in packaged guides ([#391](https://github.com/opsd-io/opsd-cli/issues/391)) ([3f9f6c3](https://github.com/opsd-io/opsd-cli/commit/3f9f6c3aa0b25ca834d4f7e0c4c7e2bbc33f1166))

## [0.5.0](https://github.com/opsd-io/opsd-cli/compare/v0.4.1...v0.5.0) (2026-12-20)


Profiles now ask only for the provider and region. Remove saved tokens
from older profiles and supply credentials when deploying with OpenTofu or Terraform.

### Migrating profiles

- Run `opsd config profile remove-token work` for the `work` profile in each affected workspace. This deletes the local copy without revoking the token at DigitalOcean.
- Revoke any exposed token at the provider. Supply a replacement through `TF_VAR_digitalocean_token` only when planning or applying infrastructure.
- Use the [corrected 0.5.0 installation guide](https://opsd.io/docs/releases/0.5.0/installation) if an archived guide points to 0.4.1.

### Features

* **ci:** check the local toolchain before integration tests and packaging ([#349](https://github.com/opsd-io/opsd-cli/issues/349)) ([2992fa4](https://github.com/opsd-io/opsd-cli/commit/2992fa4cf9e7d681afed4c3d46d17597046b1442))


### Bug Fixes

* **ci:** pin manual integration runs to valid revisions ([#347](https://github.com/opsd-io/opsd-cli/issues/347)) ([2d26f64](https://github.com/opsd-io/opsd-cli/commit/2d26f648df3686babb4e01e4198253662df97647))
* **ci:** run MCP qualification once per push to main ([#350](https://github.com/opsd-io/opsd-cli/issues/350)) ([8189ce0](https://github.com/opsd-io/opsd-cli/commit/8189ce0a9cd52bd3c2ad89c74ebfdc45af0e59cb))
* **cli:** distinguish missing provider metadata from invalid catalogs ([#343](https://github.com/opsd-io/opsd-cli/issues/343)) ([8a37285](https://github.com/opsd-io/opsd-cli/commit/8a37285974dd4bdd8a14b5aea29a00de2e81eea3)), closes [#332](https://github.com/opsd-io/opsd-cli/issues/332)
* **cli:** keep cloud tokens out of profile setup ([#346](https://github.com/opsd-io/opsd-cli/issues/346)) ([d4135a0](https://github.com/opsd-io/opsd-cli/commit/d4135a0a14c6b89e0a5854b5c2c9aa24f6a2fc3e))
* **cli:** reject incomplete updates in plan verification ([#355](https://github.com/opsd-io/opsd-cli/issues/355)) ([44035af](https://github.com/opsd-io/opsd-cli/commit/44035af4bff7331ebe2f11f9a1f8e571c0f1cec2))
* **cli:** save manifest edits atomically ([#342](https://github.com/opsd-io/opsd-cli/issues/342)) ([84dc176](https://github.com/opsd-io/opsd-cli/commit/84dc176e0cc26a315440ea06cbc760823df07d84)), closes [#331](https://github.com/opsd-io/opsd-cli/issues/331)
* **cli:** use the pinned provider catalog for manifest operations ([#340](https://github.com/opsd-io/opsd-cli/issues/340)) ([82f76a7](https://github.com/opsd-io/opsd-cli/commit/82f76a768f203e68ae4244af17f6bad472b614e0)), closes [#330](https://github.com/opsd-io/opsd-cli/issues/330)

## [0.4.1](https://github.com/opsd-io/opsd-cli/compare/v0.4.0...v0.4.1) (2026-12-19)


### Bug Fixes

* **cli:** check Linux glibc before installation (2.38 for 0.4.0 amd64) ([#321](https://github.com/opsd-io/opsd-cli/issues/321)) ([755f78c](https://github.com/opsd-io/opsd-cli/commit/755f78ccaad03cb8a31acc302c4e5057b50fb34b))
* **cli:** fail incomplete verification and output arguments ([#311](https://github.com/opsd-io/opsd-cli/issues/311)) ([f3d7248](https://github.com/opsd-io/opsd-cli/commit/f3d724850e309adf4cf732c4af92c3b446a35a2b))
* **cli:** handle wizard EOF and numeric defaults and measure subprocess coverage ([#316](https://github.com/opsd-io/opsd-cli/issues/316)) ([2de6a76](https://github.com/opsd-io/opsd-cli/commit/2de6a76a3eef5614f5d812c9aa58e37303b5c9b1))
* **cli:** preserve reviewed provider selections during Exit Pack takeover ([#322](https://github.com/opsd-io/opsd-cli/issues/322)) ([8e54fa4](https://github.com/opsd-io/opsd-cli/commit/8e54fa4f4192260412f9be8033f55cbcbabb7ee8))
* **cli:** preserve synchronized module revisions across repeated initialization ([#318](https://github.com/opsd-io/opsd-cli/issues/318)) ([f6d7d4e](https://github.com/opsd-io/opsd-cli/commit/f6d7d4ebbf7db07957bae98f619ef1ffd66e65b8))
* **cli:** protect profile input and local configuration ([#310](https://github.com/opsd-io/opsd-cli/issues/310)) ([f97ec40](https://github.com/opsd-io/opsd-cli/commit/f97ec400dbca042318804037be67ffce5e9d3d66))
* **cli:** quote Kubernetes node label keys in generated HCL ([#312](https://github.com/opsd-io/opsd-cli/issues/312)) ([0cd5f20](https://github.com/opsd-io/opsd-cli/commit/0cd5f2061b7ee520af42edfb62670cf5687dc7ec))
* **cli:** reject ambiguous YAML before processing manifests ([#309](https://github.com/opsd-io/opsd-cli/issues/309)) ([55ee29a](https://github.com/opsd-io/opsd-cli/commit/55ee29ab308b6e0359cd0b29bd431dba5abee2a9))
* **cli:** reject inconsistent module pins before render and Exit Pack export ([#319](https://github.com/opsd-io/opsd-cli/issues/319)) ([7493f35](https://github.com/opsd-io/opsd-cli/commit/7493f35ba9ba0ed88adf58195170e13e37cac930))
* **cli:** restore the workspace lock when render publication fails ([#320](https://github.com/opsd-io/opsd-cli/issues/320)) ([926c444](https://github.com/opsd-io/opsd-cli/commit/926c444d71cbfedcd85200ad2a501a8b0e7b7c93))
* **cli:** use the effective profile region for new manifests ([#313](https://github.com/opsd-io/opsd-cli/issues/313)) ([1feff3f](https://github.com/opsd-io/opsd-cli/commit/1feff3fa4d10385b0188fcfc691d1bfc41d572e8))
* **cli:** validate DOKS autoscaling bounds and VPC reuse ([#314](https://github.com/opsd-io/opsd-cli/issues/314)) ([c7b1550](https://github.com/opsd-io/opsd-cli/commit/c7b155088f152f5f5e7453b702a6fc312496fd85))
* **cli:** validate port ranges and legacy GitOps sources ([#317](https://github.com/opsd-io/opsd-cli/issues/317)) ([9152d67](https://github.com/opsd-io/opsd-cli/commit/9152d67682bc77cbc82a9372e1897e8f885620dd))

## [0.4.0](https://github.com/opsd-io/opsd-cli/compare/v0.3.0...v0.4.0) (2026-12-16)


### Features

* **cli:** validate Kubernetes module values before Helm ([#269](https://github.com/opsd-io/opsd-cli/issues/269)) ([41f69fe](https://github.com/opsd-io/opsd-cli/commit/41f69fefa92fb2decd44026684fc37b9ec1af51d))


### Bug Fixes

* **ci:** handle approval before the first release qualification job ([#293](https://github.com/opsd-io/opsd-cli/issues/293)) ([401d471](https://github.com/opsd-io/opsd-cli/commit/401d471885993ccca6745a93763bf47edff8bf35))
* **cli:** align lifecycle verification with qualified DOKS versions ([#275](https://github.com/opsd-io/opsd-cli/issues/275)) ([f89e517](https://github.com/opsd-io/opsd-cli/commit/f89e517e7d14d2ee5f0a54a7fa3a2477af18deb1))
* **cli:** confirm the bootstrap target and clarify the local DOKS preview ([#292](https://github.com/opsd-io/opsd-cli/issues/292)) ([380d2e2](https://github.com/opsd-io/opsd-cli/commit/380d2e2027bf9cdb25c430b149ba6009188b87ca))
* **cli:** enforce DOKS capabilities and render worker scaling ([#266](https://github.com/opsd-io/opsd-cli/issues/266)) ([fd80170](https://github.com/opsd-io/opsd-cli/commit/fd80170fb35ee3b56edcd1ced6106c9762ee125e))
* **release:** check candidate freshness and align the 0.4.0 guides ([#291](https://github.com/opsd-io/opsd-cli/issues/291)) ([a3fd909](https://github.com/opsd-io/opsd-cli/commit/a3fd909cdd0367f1841f2d8910871c59ceb3d68a))
* **release:** pin DigitalOcean modules for CLI qualification ([#268](https://github.com/opsd-io/opsd-cli/issues/268)) ([a01cf01](https://github.com/opsd-io/opsd-cli/commit/a01cf0127d5af4dcccb07af85d9b94bf4a181b6d))

## [0.3.0](https://github.com/opsd-io/opsd-cli/compare/v0.2.1...v0.3.0) (2026-12-14)


### Features

* **cli:** publish the Environment schema and align Argo CD Helm sources ([#237](https://github.com/opsd-io/opsd-cli/issues/237)) ([abe9576](https://github.com/opsd-io/opsd-cli/commit/abe9576bd820ba412ba44faac5aa7f4f26a9ceb1))
* **cli:** validate manifest types and add atomic renders with offline diff ([#236](https://github.com/opsd-io/opsd-cli/issues/236)) ([920ab14](https://github.com/opsd-io/opsd-cli/commit/920ab14aa47ca498ba72f3b4852d9e3454fd265d))


### Bug Fixes

* **ci:** restore release qualification exemptions for ordinary PRs ([#235](https://github.com/opsd-io/opsd-cli/issues/235)) ([3daf08d](https://github.com/opsd-io/opsd-cli/commit/3daf08d94707abfb9b5ce57d9735a1b8a8203ae7))
* **cli:** enforce manifest destroy protection and verify saved plans ([#234](https://github.com/opsd-io/opsd-cli/issues/234)) ([b2122e1](https://github.com/opsd-io/opsd-cli/commit/b2122e16e8df8910175435eb056da71dfb787c73))
* **cli:** make Exit Pack module sources portable ([#218](https://github.com/opsd-io/opsd-cli/issues/218)) ([c8c6c02](https://github.com/opsd-io/opsd-cli/commit/c8c6c027b5f2394f0243613381f65e37fda38256))
* **cli:** restrict Exit Pack to handoff artifacts ([#217](https://github.com/opsd-io/opsd-cli/issues/217)) ([1352fea](https://github.com/opsd-io/opsd-cli/commit/1352fead170df10e65c0c03419bc60cf1a0e9cda))

## [0.2.1](https://github.com/opsd-io/opsd-cli/compare/v0.2.0...v0.2.1) (2026-12-12)


### Bug Fixes

* **cli:** honor the DigitalOcean token environment variable ([#207](https://github.com/opsd-io/opsd-cli/issues/207)) ([e9635d7](https://github.com/opsd-io/opsd-cli/commit/e9635d7fcc05f8eae6b546ab84da4f2b300600ac))

## [0.2.0](https://github.com/opsd-io/opsd-cli/compare/v0.1.0...v0.2.0) (2026-12-01)


### Features

* **cli:** add Argo CD bootstrap command ([#147](https://github.com/opsd-io/opsd-cli/issues/147)) ([d10dda3](https://github.com/opsd-io/opsd-cli/commit/d10dda36605d27ff55b4e7481a753d7452b7807b))
* **cli:** add client GitOps repository configuration ([#148](https://github.com/opsd-io/opsd-cli/issues/148)) ([fdd5dc1](https://github.com/opsd-io/opsd-cli/commit/fdd5dc1e0841c91dcd0f9b3fd7bb9aa166fb5008))
* **cli:** add DigitalOcean ExternalDNS integration ([#155](https://github.com/opsd-io/opsd-cli/issues/155)) ([918fd8e](https://github.com/opsd-io/opsd-cli/commit/918fd8ecee706bfca56aee76f57fd916bd4bd78a))
* **cli:** add DNS-01 certificates to DOKS gateways ([#154](https://github.com/opsd-io/opsd-cli/issues/154)) ([62b60e4](https://github.com/opsd-io/opsd-cli/commit/62b60e4eb380a42c21c768194fdb29611968558f))
* **cli:** add locked Kubernetes module sources ([#139](https://github.com/opsd-io/opsd-cli/issues/139)) ([8c35661](https://github.com/opsd-io/opsd-cli/commit/8c3566197ec94407c65fb1d129a82f9b2d9c2632))
* **cli:** add portable installer and document MCP setup ([#180](https://github.com/opsd-io/opsd-cli/issues/180)) ([26cb405](https://github.com/opsd-io/opsd-cli/commit/26cb405d5091b7ebeec9a028c762d4f47bcbfc33))
* **cli:** configure private Argo CD repository access ([#151](https://github.com/opsd-io/opsd-cli/issues/151)) ([1281247](https://github.com/opsd-io/opsd-cli/commit/128124746c7723fee1b614f88caa6469953230bc))
* **cli:** define bastion access contract ([#141](https://github.com/opsd-io/opsd-cli/issues/141)) ([a322558](https://github.com/opsd-io/opsd-cli/commit/a322558f62330050b2776d2d7873c82b42d812c0))
* **cli:** define Kubernetes module metadata format ([#138](https://github.com/opsd-io/opsd-cli/issues/138)) ([07bdbd0](https://github.com/opsd-io/opsd-cli/commit/07bdbd0935b682c8dd7d9dfd92fada7700302365))
* **cli:** define ordered Kubernetes layer contract ([#136](https://github.com/opsd-io/opsd-cli/issues/136)) ([471c437](https://github.com/opsd-io/opsd-cli/commit/471c43748ebf95f2e9deac18c65afd6c2c045ce6))
* **cli:** expose explicit MCP platform workflows ([#178](https://github.com/opsd-io/opsd-cli/issues/178)) ([2093800](https://github.com/opsd-io/opsd-cli/commit/2093800138b144f3517b4471f044259898a9cc9b))
* **cli:** extend Kubernetes platform manifest contract ([#140](https://github.com/opsd-io/opsd-cli/issues/140)) ([2a7c97e](https://github.com/opsd-io/opsd-cli/commit/2a7c97ec4e882c49f74309c755adf40f71b0e3b1))
* **cli:** lock Kubernetes Helm artifacts ([0fee2a7](https://github.com/opsd-io/opsd-cli/commit/0fee2a72f972461d3c61d84e94c91230761e1f98))
* **cli:** lock Kubernetes modules and charts ([#158](https://github.com/opsd-io/opsd-cli/issues/158)) ([0fee2a7](https://github.com/opsd-io/opsd-cli/commit/0fee2a72f972461d3c61d84e94c91230761e1f98))
* **cli:** materialize pinned OPSd modules ([#157](https://github.com/opsd-io/opsd-cli/issues/157)) ([b6bb590](https://github.com/opsd-io/opsd-cli/commit/b6bb590e38d79d0efded784f6ade0520f8b5add4))
* **cli:** order Argo CD layer sync ([#150](https://github.com/opsd-io/opsd-cli/issues/150)) ([9241561](https://github.com/opsd-io/opsd-cli/commit/92415614f876e689d18f454e71ae1913f0771aea))
* **cli:** render Argo CD root application and projects ([#149](https://github.com/opsd-io/opsd-cli/issues/149)) ([5f82403](https://github.com/opsd-io/opsd-cli/commit/5f824037e89c9d685f69abdd626fbce85af105fa))
* **cli:** render External Secrets Operator ([#156](https://github.com/opsd-io/opsd-cli/issues/156)) ([3b421c3](https://github.com/opsd-io/opsd-cli/commit/3b421c3381bd47a471b5a8bf8d88f19aad1a5e49))
* **cli:** render monitoring charts and GitOps applications ([#191](https://github.com/opsd-io/opsd-cli/issues/191)) ([d7e3fb6](https://github.com/opsd-io/opsd-cli/commit/d7e3fb692dd55ead6dae4270349c3a89b43833c9))
* **cli:** render optional DOKS Gateway profiles ([#153](https://github.com/opsd-io/opsd-cli/issues/153)) ([2f7e704](https://github.com/opsd-io/opsd-cli/commit/2f7e70419e7bd1966ae0c120202b9b9cd44959ba))
* **cli:** render pinned Kubernetes platform charts ([#159](https://github.com/opsd-io/opsd-cli/issues/159)) ([da6ac76](https://github.com/opsd-io/opsd-cli/commit/da6ac76b255fbdbca1ecf7c7379448da0f6fd09f))
* **cli:** validate DOKS Gateway API prerequisites ([#152](https://github.com/opsd-io/opsd-cli/issues/152)) ([e02e713](https://github.com/opsd-io/opsd-cli/commit/e02e71320a15912ae4ef7f83164844487c52a1ae))
* **cli:** validate rendered Kubernetes platform ([#160](https://github.com/opsd-io/opsd-cli/issues/160)) ([7620c4b](https://github.com/opsd-io/opsd-cli/commit/7620c4bc7d0c3cbb23483d6bd9498d25861f52c9))
* **cli:** warn on unsafe DOKS control plane access ([#142](https://github.com/opsd-io/opsd-cli/issues/142)) ([a3d2745](https://github.com/opsd-io/opsd-cli/commit/a3d2745648fe13f2dba43f0f890bde0dcd99def0))


### Bug Fixes

* **cli:** allow bastion egress to the DOKS control plane ([#193](https://github.com/opsd-io/opsd-cli/issues/193)) ([fa7f39e](https://github.com/opsd-io/opsd-cli/commit/fa7f39e09eb29a4c2efdae97699fd5ddbd256882))
* **cli:** enforce MCP mutation confirmation ([#176](https://github.com/opsd-io/opsd-cli/issues/176)) ([780f851](https://github.com/opsd-io/opsd-cli/commit/780f8515295e79946158ae99d0e58e5241249b8f))
* **cli:** execute MCP workflow tools through the CLI ([#175](https://github.com/opsd-io/opsd-cli/issues/175)) ([4b7ac2a](https://github.com/opsd-io/opsd-cli/commit/4b7ac2a23d7e0eb51ac0351cbe6357325e1d9464))
* **cli:** preserve MCP workspace context and resource ownership ([#177](https://github.com/opsd-io/opsd-cli/issues/177)) ([0d49b74](https://github.com/opsd-io/opsd-cli/commit/0d49b74ee7036b365a5a3ecf1592fe20f1878016))
* **cli:** qualify MCP workflows and relocatable bundles ([#179](https://github.com/opsd-io/opsd-cli/issues/179)) ([1cb7da3](https://github.com/opsd-io/opsd-cli/commit/1cb7da3652d75e01846320683b8dd80a36e2e25e))
* **cli:** restore MCP stdio with the 2026-07-28 protocol ([#174](https://github.com/opsd-io/opsd-cli/issues/174)) ([f38a87f](https://github.com/opsd-io/opsd-cli/commit/f38a87fba6b8ef5b42bee76ef4666b53e74247b7))

## [0.1.0](https://github.com/opsd-io/opsd-cli/compare/v2.1.0...v0.1.0) (2026-09-21)


### ⚠ BREAKING CHANGES

* **cli:** use DigitalOcean cache names ([#42](https://github.com/opsd-io/opsd-cli/issues/42))

### Features

* add cli release bundles ([#5](https://github.com/opsd-io/opsd-cli/issues/5)) ([9e8a907](https://github.com/opsd-io/opsd-cli/commit/9e8a9072e7f9732c8dee36d554967eef3e694f52))
* add shared workflows ([d9e10d9](https://github.com/opsd-io/opsd-cli/commit/d9e10d92c23efb532b1dd940f2832f13794ba450))
* add shared workflows ([249f719](https://github.com/opsd-io/opsd-cli/commit/249f7193c4432b9172c06a23a1bb99d93d0efd86))
* automate CLI version bumps ([#10](https://github.com/opsd-io/opsd-cli/issues/10)) ([8ddf094](https://github.com/opsd-io/opsd-cli/commit/8ddf094c741502f60ee0ab8c8ac2f0a14147a826))
* **ci:** add private integration test caller ([c292a13](https://github.com/opsd-io/opsd-cli/commit/c292a133beb676c8151dfe2b93499a3a6001ab8e))
* **cli:** separate project resource assignments ([#43](https://github.com/opsd-io/opsd-cli/issues/43)) ([6abc78b](https://github.com/opsd-io/opsd-cli/commit/6abc78bd6570b358b0e574e77396e8619caaa97a))
* **cli:** use DigitalOcean cache names ([#42](https://github.com/opsd-io/opsd-cli/issues/42)) ([b6a7465](https://github.com/opsd-io/opsd-cli/commit/b6a746518f297d681186e00e58a83b0a8d3ff367))
* prepare opsd-cli foundation release ([#4](https://github.com/opsd-io/opsd-cli/issues/4)) ([9a41636](https://github.com/opsd-io/opsd-cli/commit/9a416360159e9184aaa25d174a715a71859d65d4))
* run public infrastructure plan ([#24](https://github.com/opsd-io/opsd-cli/issues/24)) ([432e627](https://github.com/opsd-io/opsd-cli/commit/432e6275696a26131603b386722507534482f010))


### Bug Fixes

* **ci:** identify qualification runs uniquely ([#49](https://github.com/opsd-io/opsd-cli/issues/49)) ([c4f18c5](https://github.com/opsd-io/opsd-cli/commit/c4f18c54ac4b37101ec1ee0e803ed0b63c3f3496))
* **ci:** remove temporary release overrides ([#39](https://github.com/opsd-io/opsd-cli/issues/39)) ([795bdd8](https://github.com/opsd-io/opsd-cli/commit/795bdd8785c70aa5e69d6aaa2c83c0d85a9896c1))
* **ci:** set release please changelog baseline ([#37](https://github.com/opsd-io/opsd-cli/issues/37)) ([5016b14](https://github.com/opsd-io/opsd-cli/commit/5016b1408ca804d7f50b9d537d58b63bc963994d))
* clean withdrawn release entries ([#30](https://github.com/opsd-io/opsd-cli/issues/30)) ([bb5711e](https://github.com/opsd-io/opsd-cli/commit/bb5711e8e17271e421015577dded3b77c3fd7d2e))
* **cli:** exclude vpc from project resources ([#35](https://github.com/opsd-io/opsd-cli/issues/35)) ([7edb35f](https://github.com/opsd-io/opsd-cli/commit/7edb35f2414c3c09634ebdbf93672e006d437f04))
* configure Ruby release component ([#15](https://github.com/opsd-io/opsd-cli/issues/15)) ([7b63d61](https://github.com/opsd-io/opsd-cli/commit/7b63d611f666dca3e13b38799d1160c6f46e68af))
* force CLI release 1.0.1 ([#29](https://github.com/opsd-io/opsd-cli/issues/29)) ([705c385](https://github.com/opsd-io/opsd-cli/commit/705c38552765789cc8022f752e3ccc52badf128d))
* force initial CLI release version ([#21](https://github.com/opsd-io/opsd-cli/issues/21)) ([c5e96c2](https://github.com/opsd-io/opsd-cli/commit/c5e96c26dfbdd81519fa29fa91159c844ee7bf76))
* initialize CLI release version ([#19](https://github.com/opsd-io/opsd-cli/issues/19)) ([a2ca647](https://github.com/opsd-io/opsd-cli/commit/a2ca647b4b54ce14b7cd530bc93ac24ed062d4d2))
* make foundation tests self-contained ([#8](https://github.com/opsd-io/opsd-cli/issues/8)) ([1bab4ee](https://github.com/opsd-io/opsd-cli/commit/1bab4eeff9cf1a38b3f6a240b83a9733cc07aa55))
* public plan workflow inputs ([#25](https://github.com/opsd-io/opsd-cli/issues/25)) ([2b395da](https://github.com/opsd-io/opsd-cli/commit/2b395daa3c28ddb708e4dd95b52796b3e05562c3))
* publish cli release assets ([#6](https://github.com/opsd-io/opsd-cli/issues/6)) ([d4c549b](https://github.com/opsd-io/opsd-cli/commit/d4c549b2257d051220bb5b0c0f08327d63f0a123))
* **release:** reset first CLI release to 0.1.0 ([#47](https://github.com/opsd-io/opsd-cli/issues/47)) ([50ed00e](https://github.com/opsd-io/opsd-cli/commit/50ed00efac488c29c9a0b7dfe6ad998f51b13cc6))
* render optional Kubernetes Redis ([#26](https://github.com/opsd-io/opsd-cli/issues/26)) ([e822e32](https://github.com/opsd-io/opsd-cli/commit/e822e325442aa81aff2ee1dce8317b2dc9f09c27))
* restore CLI version after withdrawn release ([#27](https://github.com/opsd-io/opsd-cli/issues/27)) ([f1603d5](https://github.com/opsd-io/opsd-cli/commit/f1603d58659c9253f63765b5d34450cbc6788e02))

## [2.1.0](https://github.com/opsd-io/opsd-cli/compare/v2.0.0...v2.1.0) (2026-09-17)


### Features

* **cli:** separate project resource assignments ([#43](https://github.com/opsd-io/opsd-cli/issues/43)) ([6abc78b](https://github.com/opsd-io/opsd-cli/commit/6abc78bd6570b358b0e574e77396e8619caaa97a))

## [2.0.0](https://github.com/opsd-io/opsd-cli/compare/v1.0.1...v2.0.0) (2026-09-17)


### ⚠ BREAKING CHANGES

* **cli:** use DigitalOcean cache names ([#42](https://github.com/opsd-io/opsd-cli/issues/42))

### Features

* **cli:** use DigitalOcean cache names ([#42](https://github.com/opsd-io/opsd-cli/issues/42)) ([b6a7465](https://github.com/opsd-io/opsd-cli/commit/b6a746518f297d681186e00e58a83b0a8d3ff367))


### Bug Fixes

* **ci:** remove temporary release overrides ([#39](https://github.com/opsd-io/opsd-cli/issues/39)) ([795bdd8](https://github.com/opsd-io/opsd-cli/commit/795bdd8785c70aa5e69d6aaa2c83c0d85a9896c1))

## [1.0.1](https://github.com/opsd-io/opsd-cli/compare/v1.1.0...v1.0.1) (2026-09-16)


### Features

* add cli release bundles ([#5](https://github.com/opsd-io/opsd-cli/issues/5)) ([9e8a907](https://github.com/opsd-io/opsd-cli/commit/9e8a9072e7f9732c8dee36d554967eef3e694f52))
* add shared workflows ([d9e10d9](https://github.com/opsd-io/opsd-cli/commit/d9e10d92c23efb532b1dd940f2832f13794ba450))
* add shared workflows ([249f719](https://github.com/opsd-io/opsd-cli/commit/249f7193c4432b9172c06a23a1bb99d93d0efd86))
* automate CLI version bumps ([#10](https://github.com/opsd-io/opsd-cli/issues/10)) ([8ddf094](https://github.com/opsd-io/opsd-cli/commit/8ddf094c741502f60ee0ab8c8ac2f0a14147a826))
* **ci:** add private integration test caller ([c292a13](https://github.com/opsd-io/opsd-cli/commit/c292a133beb676c8151dfe2b93499a3a6001ab8e))
* prepare opsd-cli foundation release ([#4](https://github.com/opsd-io/opsd-cli/issues/4)) ([9a41636](https://github.com/opsd-io/opsd-cli/commit/9a416360159e9184aaa25d174a715a71859d65d4))
* run public infrastructure plan ([#24](https://github.com/opsd-io/opsd-cli/issues/24)) ([432e627](https://github.com/opsd-io/opsd-cli/commit/432e6275696a26131603b386722507534482f010))


### Bug Fixes

* **ci:** set release please changelog baseline ([#37](https://github.com/opsd-io/opsd-cli/issues/37)) ([5016b14](https://github.com/opsd-io/opsd-cli/commit/5016b1408ca804d7f50b9d537d58b63bc963994d))
* clean withdrawn release entries ([#30](https://github.com/opsd-io/opsd-cli/issues/30)) ([bb5711e](https://github.com/opsd-io/opsd-cli/commit/bb5711e8e17271e421015577dded3b77c3fd7d2e))
* **cli:** exclude vpc from project resources ([#35](https://github.com/opsd-io/opsd-cli/issues/35)) ([7edb35f](https://github.com/opsd-io/opsd-cli/commit/7edb35f2414c3c09634ebdbf93672e006d437f04))
* configure Ruby release component ([#15](https://github.com/opsd-io/opsd-cli/issues/15)) ([7b63d61](https://github.com/opsd-io/opsd-cli/commit/7b63d611f666dca3e13b38799d1160c6f46e68af))
* force CLI release 1.0.1 ([#29](https://github.com/opsd-io/opsd-cli/issues/29)) ([705c385](https://github.com/opsd-io/opsd-cli/commit/705c38552765789cc8022f752e3ccc52badf128d))
* force initial CLI release version ([#21](https://github.com/opsd-io/opsd-cli/issues/21)) ([c5e96c2](https://github.com/opsd-io/opsd-cli/commit/c5e96c26dfbdd81519fa29fa91159c844ee7bf76))
* initialize CLI release version ([#19](https://github.com/opsd-io/opsd-cli/issues/19)) ([a2ca647](https://github.com/opsd-io/opsd-cli/commit/a2ca647b4b54ce14b7cd530bc93ac24ed062d4d2))
* make foundation tests self-contained ([#8](https://github.com/opsd-io/opsd-cli/issues/8)) ([1bab4ee](https://github.com/opsd-io/opsd-cli/commit/1bab4eeff9cf1a38b3f6a240b83a9733cc07aa55))
* public plan workflow inputs ([#25](https://github.com/opsd-io/opsd-cli/issues/25)) ([2b395da](https://github.com/opsd-io/opsd-cli/commit/2b395daa3c28ddb708e4dd95b52796b3e05562c3))
* publish cli release assets ([#6](https://github.com/opsd-io/opsd-cli/issues/6)) ([d4c549b](https://github.com/opsd-io/opsd-cli/commit/d4c549b2257d051220bb5b0c0f08327d63f0a123))
* render optional Kubernetes Redis ([#26](https://github.com/opsd-io/opsd-cli/issues/26)) ([e822e32](https://github.com/opsd-io/opsd-cli/commit/e822e325442aa81aff2ee1dce8317b2dc9f09c27))
* restore CLI version after withdrawn release ([#27](https://github.com/opsd-io/opsd-cli/issues/27)) ([f1603d5](https://github.com/opsd-io/opsd-cli/commit/f1603d58659c9253f63765b5d34450cbc6788e02))

## 1.0.0 (2026-09-15)


### Features

* add cli release bundles ([#5](https://github.com/opsd-io/opsd-cli/issues/5)) ([9e8a907](https://github.com/opsd-io/opsd-cli/commit/9e8a9072e7f9732c8dee36d554967eef3e694f52))
* add shared workflows ([d9e10d9](https://github.com/opsd-io/opsd-cli/commit/d9e10d92c23efb532b1dd940f2832f13794ba450))
* add shared workflows ([249f719](https://github.com/opsd-io/opsd-cli/commit/249f7193c4432b9172c06a23a1bb99d93d0efd86))
* prepare opsd-cli foundation release ([#4](https://github.com/opsd-io/opsd-cli/issues/4)) ([9a41636](https://github.com/opsd-io/opsd-cli/commit/9a416360159e9184aaa25d174a715a71859d65d4))

## 0.1.0

2026-04-20

Initial public release baseline for OPSd CLI.

This baseline captures the first usable CLI line and starts the public changelog
from a clean release point so future entries can be appended without rewriting
history.

### Features

- portable CLI bundles for Linux amd64 and macOS Apple Silicon
- blueprint discovery, manifest initialization, validation, render, and growth flows
- module release locking for deterministic renders
- shell completion for bash, zsh, and fish
- composer-based OpenTofu output generation

### Fixes

- preserve DNS defaults in blueprint manifests
- tighten manifest validation for unsupported combinations
- correct blueprint completion and manifest completion paths
- stabilize portable bundle and runtime validation
- reuse local workspace modules from lockfile during repeated renders

### Docs

- bootstrap the public documentation set
- standardize CLI help and release documentation
- add release packaging and release process guidance
