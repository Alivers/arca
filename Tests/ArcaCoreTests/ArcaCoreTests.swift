import Foundation
import ArcaCore
#if canImport(SQLite3)
import SQLite3
#endif

final class ArcaCoreTests {
    func testNativeManagedContainerAndPorts() throws {
        let row = #"{"configuration":{"id":"web","image":{"reference":"nginx:alpine"},"resources":{"cpus":2,"memoryInBytes":1073741824},"publishedPorts":[{"hostPort":8080,"containerPort":80}]},"status":{"state":"running","networks":[]}}"#
        let containers = try NativeParser.containers("[" + row + "]")
        XCTAssertEqual(containers[0].name, "web")
        XCTAssertTrue(containers[0].running)
        XCTAssertTrue(containers[0].ports.contains("8080"))
        XCTAssertEqual(containers[0].portMappings.first?.url?.absoluteString, "http://localhost:8080")
        let bound = PortMapping(hostAddress: "127.0.0.1", hostPort: 5353, containerPort: 53, transport: "UDP")
        XCTAssertNil(bound.url); XCTAssertEqual(bound.label, "5353 → 53/udp")
        XCTAssertEqual(PortMapping(hostAddress: "::1", hostPort: 8443, containerPort: 443).url?.absoluteString, "https://[::1]:8443")
        XCTAssertEqual(PortMapping(hostPort: 9443, containerPort: 443).url?.absoluteString, "https://localhost:9443")
        XCTAssertEqual(PortMapping(hostPort: 8080, containerPort: 80).url?.absoluteString, "http://localhost:8080")
        XCTAssertThrowsError(try NativeParser.containers("[{}]"))
        XCTAssertThrowsError(try NativeParser.containers(#"[{"configuration":{"id":"web","image":{"reference":"nginx:alpine"}},"status":"stopped"}]"#))
    }
    func testNativeImagesPreserveRegistryPort() throws {
        let input = #"[{"configuration":{"name":"localhost:5000/team/app:dev","descriptor":{"digest":"sha256:abc"}},"variants":[{"size":1024}]}]"#
        let image = try NativeParser.images(input)[0]
        XCTAssertEqual(image.reference, "localhost:5000/team/app:dev")
        XCTAssertEqual(image.repository, "localhost:5000/team/app")
        XCTAssertEqual(image.tag, "dev")
        XCTAssertEqual(image.digest, "sha256:abc")
        XCTAssertThrowsError(try NativeParser.images("{}"))
    }
    func testImageReferencesKeepPortsAndDigests() {
        func check(_ reference: String, _ repository: String, _ tag: String) {
            let parts = ImageReference.split(reference)
            XCTAssertEqual(parts.repository, repository); XCTAssertEqual(parts.tag, tag)
        }
        check("nginx", "nginx", "latest")
        check("nginx:alpine", "nginx", "alpine")
        check("localhost:5000/app", "localhost:5000/app", "latest")
        check("ghcr.io/team/app@sha256:abc", "ghcr.io/team/app", "<none>")
        check("app:1.0@sha256:abc", "app", "1.0")
        XCTAssertTrue(ImageReference.isValid("localhost:5000/app:dev"))
        XCTAssertFalse(ImageReference.isValid("") || ImageReference.isValid("--privileged") || ImageReference.isValid("a b"))
        let digestImage = ImageReference.displayParts(
            "docker.io/kindest/node@sha256:ce977ae6d6595e940429c2ce42fa3a5619ec2bbc60b949c0ac95",
            digest: "sha256:ce977ae6d6595e940429c2ce42fa3a5619ec2bbc60b949c0ac95"
        )
        XCTAssertEqual(digestImage.name, "kindest/node")
        XCTAssertEqual(digestImage.badge, "sha256:ce977ae6d659")
        XCTAssertTrue(digestImage.isDigestBadge)
        XCTAssertEqual(digestImage.registry, "docker.io")

        let alpine = ImageReference.displayParts("docker.io/library/alpine:latest", digest: "sha256:f59abe656b69abcd")
        XCTAssertEqual(alpine.name, "alpine")
        XCTAssertEqual(alpine.badge, "latest")
        XCTAssertFalse(alpine.isDigestBadge)
        XCTAssertEqual(alpine.registry, "docker.io")

        let custom = ImageReference.displayParts("localhost:5000/team/app:1.0", digest: "sha256:deadbeef")
        XCTAssertEqual(custom.name, "localhost:5000/team/app")
        XCTAssertEqual(custom.badge, "1.0")
        XCTAssertFalse(custom.isDigestBadge)
        XCTAssertNil(custom.registry)
    }
    func testNativeBackendUsesConfiguredCLI() {
        let config = RuntimeConfig(container: "/native/container")
        let command = config.nativeCommand(["list", "--all", "--format", "json"])
        XCTAssertEqual(command.executable, "/native/container")
        XCTAssertEqual(command.arguments, ["list", "--all", "--format", "json"])
        XCTAssertNotNil(command.environment["PATH"])
    }
    func testTokenizerDoesNotEvaluateShell() throws {
        XCTAssertEqual(try ArgumentTokenizer.split(#"--env 'MESSAGE=hello world' '' \"literal\" '$HOME'"#), ["--env", "MESSAGE=hello world", "", "\"literal\"", "$HOME"])
        XCTAssertEqual(try ArgumentTokenizer.split("a\\ b c"), ["a b", "c"])
        // Inside double quotes a backslash escapes only \ " $ and ` (POSIX), so Windows-style paths survive.
        XCTAssertEqual(try ArgumentTokenizer.split(#""C:\path" "say \"hi\"" 'a\b'"#), [#"C:\path"#, #"say "hi""#, #"a\b"#])
        XCTAssertThrowsError(try ArgumentTokenizer.split("'unclosed"))
        XCTAssertThrowsError(try ArgumentTokenizer.split("trailing\\"))
    }
    func testNativeCatalogIncludesAllFeatureGroups() {
        let groups = Set(NativeOperation.all.map(\.group))
        XCTAssertEqual(groups, Set(["Containers", "Images", "Build", "Networks", "Volumes", "Registries", "Linux Machines", "System", "Kubernetes"]))
        XCTAssertEqual(Set(NativeOperation.all.map(\.id)).count, NativeOperation.all.count)
        XCTAssertEqual(NativeOperation.groups.first, "Containers")
        XCTAssertEqual(NativeOperation.operations(in: "Kubernetes").count, 4)
        XCTAssertEqual(NativeOperation.all.count, 67)
        XCTAssertEqual(NativeOperation.named("commit")?.group, "Containers")
        XCTAssertNil(NativeOperation.named("cluster load-image"))
        // sudo is only ever typed into Terminal, never run by the app.
        XCTAssertEqual(NativeOperation.all.filter(\.admin).map(\.id), ["system dns create", "system dns delete"])
        XCTAssertTrue(NativeOperation.all.filter(\.admin).allSatisfy(\.terminal))
    }
    func testNativeHelpRejectsFallbackRootHelp() {
        XCTAssertTrue(NativeHelp.matches("USAGE: container volume create [options]", path: ["volume", "create"]))
        XCTAssertTrue(NativeHelp.matches("USAGE: cluster create [--name <name>]", path: ["cluster", "create"]))
        XCTAssertTrue(NativeHelp.matches("USAGE: cluster <subcommand>", path: ["cluster"]))
        XCTAssertFalse(NativeHelp.matches("Error: unknown command 'cluster'\nUsage: container [--debug] <subcommand>", path: ["cluster"]))
        XCTAssertFalse(NativeHelp.matches("USAGE: k8s create [--name <name>]", path: ["cluster", "create"]))
        XCTAssertEqual(NativeHelp.matches("USAGE: container [--debug] <subcommand>", path: ["volume", "create"]), false)
        XCTAssertTrue(NativeHelp.matches("USAGE: build [<options>] [<context-dir>]", path: ["build"]))
        XCTAssertTrue(NativeHelp.matches("USAGE: builder start [--cpus <cpus>]", path: ["builder", "start"]))
        XCTAssertFalse(NativeHelp.matches("USAGE: builder <subcommand>", path: ["builder", "start"]))
        XCTAssertFalse(NativeHelp.matches("USAGE: volume create", path: ["volume", "create"]))
    }
    func testRunArgumentsKeepEnvironmentLiteral() throws {
        var options = RunOptions(image: " nginx:alpine "); options.environment = ["TOKEN=$(touch /tmp/should-never-exist)", "GREETING=hello world", "  "]
        let args = try options.arguments()
        XCTAssertTrue(args.contains("TOKEN=$(touch /tmp/should-never-exist)"))
        XCTAssertTrue(args.contains("GREETING=hello world"))
        XCTAssertEqual(args.last, "nginx:alpine")
        XCTAssertNil(options.problem)
        XCTAssertTrue(RunOptions().problem?.contains("image") == true)
        options.image = "--privileged"; XCTAssertThrowsError(try options.arguments())
        options.image = "nginx"; options.environment = ["invalid"]; XCTAssertThrowsError(try options.arguments())
        var ports = RunOptions(image: "nginx"); ports.ports = ["127.0.0.1:8080:80", " 8443:443/tcp ", "", "[::1]:9000:9000"]; ports.volumes = ["/srv/data:/data"]
        let portArgs = try ports.arguments()
        XCTAssertEqual(zip(portArgs, portArgs.dropFirst()).filter { $0.0 == "--publish" }.map(\.1), ["127.0.0.1:8080:80", "8443:443/tcp", "[::1]:9000:9000"])
        XCTAssertTrue(portArgs.contains("/srv/data:/data"))
        ports.ports = ["8080"]; XCTAssertTrue(ports.problem?.contains("8080") == true)
        ports.ports = []; ports.volumes = ["data"]; XCTAssertNotNil(ports.problem)
        ports.volumes = []; ports.extraOptions = "--label 'open"; XCTAssertNotNil(ports.problem)
    }
    func testNativeDetailsAndStats() throws {
        // `container list --all --format json` as the CLI prints it (keys from the upstream encoders).
        let element = #"{"configuration":{"capAdd":[],"capDrop":[],"creationDate":"2026-10-19T08:58:41Z","id":"web","image":{"descriptor":{"digest":"sha256:5ed8","size":10229},"reference":"docker.io/library/nginx:latest"},"initProcess":{"arguments":["nginx","-g","daemon off;"],"environment":["PATH=/usr/bin","NGINX_VERSION=1.27.5"],"executable":"/docker-entrypoint.sh","rlimits":[],"supplementalGroups":[],"terminal":false,"user":{"id":{"gid":0,"uid":0}},"workingDirectory":"/"},"labels":{"com.example.role":"frontend"},"mounts":[{"destination":"/usr/share/nginx/html","options":["ro"],"source":"/Users/me/site","type":{"virtiofs":{}}},{"destination":"/data","options":[],"source":"/Users/me/Library/Application Support/com.apple.container/volumes/pgdata/volume.img","type":{"volume":{"cache":{"on":{}},"format":"ext4","name":"pgdata","sync":{"fsync":{}}}}},{"destination":"/tmp","options":["size=67108864"],"source":"tmpfs","type":{"tmpfs":{}}}],"networks":[{"network":"default","options":{"hostname":"web.test.","mtu":1280}}],"platform":{"architecture":"arm64","os":"linux","variant":"v8"},"publishedPorts":[{"containerPort":80,"count":1,"hostAddress":"0.0.0.0","hostPort":8080,"proto":"tcp"}],"publishedSockets":[],"readOnly":false,"resources":{"cpuOverhead":1,"cpus":4,"memoryInBytes":1073741824},"rosetta":false,"runtimeHandler":"container-runtime-linux","ssh":false,"sysctls":{},"useInit":false,"virtualization":false},"id":"web","status":{"networks":[{"hostname":"web.test.","ipv4Address":"192.168.64.3/24","ipv4Gateway":"192.168.64.1","macAddress":"ae:4f:12:9c:01:7d","mtu":1280,"network":"default"}],"startedDate":"2026-10-19T08:58:43Z","state":"running"}}"#
        let row = try NativeParser.containers("[" + element + "]")[0]
        XCTAssertTrue(row.running); XCTAssertTrue(row.status.hasSuffix("192.168.64.3"))
        XCTAssertEqual(row.portMappings.first?.url?.absoluteString, "http://localhost:8080")
        let d = try XCTUnwrap(row.details)
        XCTAssertEqual(d.created, ISO8601DateFormatter().date(from: "2026-10-19T08:58:41Z"))
        XCTAssertNotNil(d.started)
        XCTAssertEqual(d.command, ["/docker-entrypoint.sh", "nginx", "-g", "daemon off;"])
        XCTAssertEqual(d.user, "0:0"); XCTAssertEqual(d.workingDirectory, "/"); XCTAssertEqual(d.platform, "linux/arm64")
        XCTAssertEqual(d.environment, ["PATH=/usr/bin", "NGINX_VERSION=1.27.5"])
        XCTAssertEqual(d.mounts.map(\.kind), ["bind", "volume", "tmpfs"])
        XCTAssertEqual(d.mounts[0].readOnly, true); XCTAssertEqual(d.mounts[1].source, "pgdata")
        XCTAssertEqual(d.networks, [ContainerDetails.Network(name: "default", address: "192.168.64.3", gateway: "192.168.64.1", macAddress: "ae:4f:12:9c:01:7d", hostname: "web.test.", mtu: 1280)])
        XCTAssertEqual(d.labels, ["com.example.role": "frontend"])
        // A stopped container still names its configured networks; a raw user string is kept as typed.
        let stopped = element.replacingOccurrences(of: #""state":"running""#, with: #""state":"stopped""#)
            .replacingOccurrences(of: #""networks":[{"hostname":"web.test.","ipv4Address":"192.168.64.3/24","ipv4Gateway":"192.168.64.1","macAddress":"ae:4f:12:9c:01:7d","mtu":1280,"network":"default"}]"#, with: #""networks":[]"#)
            .replacingOccurrences(of: #"{"id":{"gid":0,"uid":0}}"#, with: #"{"raw":{"userString":"nginx"}}"#)
        let s = try XCTUnwrap(try NativeParser.containers("[" + stopped + "]")[0].details)
        XCTAssertEqual(s.networks.map(\.name), ["default"]); XCTAssertEqual(s.networks[0].address, ""); XCTAssertEqual(s.user, "nginx")
        XCTAssertNil(NativeParser.date(NSNumber(value: 0)))
        XCTAssertNotNil(NativeParser.date("2025-05-08T22:27:23.123Z"))
        // Images: creation date, attestation variants left out of the size, epoch meaning "unknown".
        let images = try NativeParser.images(#"[{"configuration":{"creationDate":"2025-05-08T22:27:23Z","descriptor":{"digest":"sha256:a856"},"name":"docker.io/library/alpine:3.20"},"id":"a856","variants":[{"platform":{"architecture":"arm64","os":"linux"},"size":4096},{"platform":{"architecture":"unknown","os":"unknown"},"size":999999}]},{"configuration":{"creationDate":"1970-01-01T00:00:00Z","descriptor":{"digest":"sha256:b"},"name":"local/app:dev"},"id":"b","variants":[]}]"#)
        XCTAssertEqual(images[0].size, ByteCountFormatter.string(fromByteCount: 4096, countStyle: .file))
        XCTAssertNotNil(images[0].created); XCTAssertNil(images[1].created)
        XCTAssertTrue(ImageReference.sameImage("docker.io/library/nginx:latest", "nginx"))
        XCTAssertTrue(ImageReference.sameImage("docker.io/team/app:1", "team/app:1"))
        XCTAssertFalse(ImageReference.sameImage("nginx:alpine", "nginx"))
        XCTAssertFalse(ImageReference.sameImage("ghcr.io/team/app:1", "team/app:1"))
        // Stats: cpuUtilization reported directly.
        let first = try NativeParser.stats(#"[{"blockReadBytes":4718592,"cpuUsageUsec":1000000,"cpuUtilization":0.425,"id":"web","memoryLimitBytes":1073741824,"memoryUsageBytes":47431680,"networkRxBytes":1000,"networkTxBytes":500,"numProcesses":3}]"#)[0]
        let second = try NativeParser.stats(#"[{"cpuUsageUsec":2000000,"id":"web","memoryUsageBytes":50000000,"networkRxBytes":3000}]"#)[0]
        XCTAssertEqual(first.cpuUtilization, 0.425); XCTAssertEqual(first.cpuPercent, 42.5)
        XCTAssertNil(second.cpuUtilization); XCTAssertNil(second.cpuPercent)
        XCTAssertEqual(try NativeParser.stats("[]\n").count, 0)
    }
    func testRunFormFlags() throws {
        var options = RunOptions(image: "nginx:alpine")
        options.network = "dev-net"; options.removeWhenStopped = true; options.architecture = "amd64"
        options.workingDirectory = "/app"; options.entrypoint = "/bin/sh"; options.user = "1000:1000"
        options.labels = ["team=web", " "]; options.useInit = true; options.readOnly = true
        let args = try options.arguments()
        func value(after flag: String) -> String? { zip(args, args.dropFirst()).first { $0.0 == flag }?.1 }
        XCTAssertEqual(value(after: "--network"), "dev-net"); XCTAssertEqual(value(after: "--arch"), "amd64")
        XCTAssertEqual(value(after: "--workdir"), "/app"); XCTAssertEqual(value(after: "--entrypoint"), "/bin/sh")
        XCTAssertEqual(value(after: "--user"), "1000:1000"); XCTAssertEqual(value(after: "--label"), "team=web")
        XCTAssertTrue(args.contains("--rm") && args.contains("--init") && args.contains("--read-only"))
        XCTAssertEqual(args.last, "nginx:alpine")
        XCTAssertFalse(try RunOptions(image: "nginx").arguments().contains("--rm"))
        options.workingDirectory = "app"; XCTAssertNotNil(options.problem); options.workingDirectory = ""
        options.entrypoint = "--privileged"; XCTAssertNotNil(options.problem); options.entrypoint = ""
        options.user = "root user"; XCTAssertNotNil(options.problem); options.user = ""
        options.network = "a b"; XCTAssertNotNil(options.problem); options.network = ""
        options.architecture = "riscv"; XCTAssertNotNil(options.problem); options.architecture = ""
        options.labels = ["novalue"]; XCTAssertNotNil(options.problem)
    }
    func testBuildNetworkAndVolumeForms() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("arca-build-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let dockerfile = folder + "/Dockerfile.dev"
        _ = FileManager.default.createFile(atPath: dockerfile, contents: Data("FROM scratch\n".utf8))
        var build = BuildOptions(dropped: dockerfile)
        XCTAssertEqual(build.context, folder); XCTAssertEqual(build.dockerfile, dockerfile)
        XCTAssertTrue(build.problem?.contains("tag") == true)
        build.tags = ["local/app:dev", ""]; build.buildArgs = ["VERSION=1 2"]; build.target = "prod"; build.platform = "linux/amd64"; build.noCache = true
        XCTAssertEqual(try build.arguments(), ["build", "--progress", "plain", "--tag", "local/app:dev", "--file", dockerfile, "--build-arg", "VERSION=1 2",
                                               "--target", "prod", "--platform", "linux/amd64", "--no-cache", folder])
        XCTAssertEqual(BuildOptions(dropped: folder).context, folder); XCTAssertEqual(BuildOptions(dropped: folder).dockerfile, "")
        build.context = "relative"; XCTAssertNotNil(build.problem)
        var network = NetworkOptions(); network.name = "dev-net"; network.subnet = "192.168.100.0/24"; network.hostOnly = true
        XCTAssertEqual(try network.arguments(), ["network", "create", "--internal", "--subnet", "192.168.100.0/24", "dev-net"])
        network.subnet = "192.168.100.0"; XCTAssertNotNil(network.problem)
        network.subnet = ""; network.name = "-x"; XCTAssertThrowsError(try network.arguments())
        var volume = VolumeOptions(); volume.name = "app-data"; volume.size = "10g"; volume.labels = ["tier=db"]
        XCTAssertEqual(try volume.arguments(), ["volume", "create", "-s", "10g", "--label", "tier=db", "app-data"])
        volume.size = "ten"; XCTAssertNotNil(volume.problem)
    }
    func testApple180Features() throws {
        // container list --label: presence or exact value, split at the first `=`, all filters must match.
        XCTAssertEqual(try ContainerLabelFilter("env"), .presence(key: "env"))
        XCTAssertEqual(try ContainerLabelFilter("env=a=b"), .exact(key: "env", value: "a=b"))
        XCTAssertEqual(try ContainerLabelFilter("env="), .exact(key: "env", value: ""))
        XCTAssertThrowsError(try ContainerLabelFilter("")); XCTAssertThrowsError(try ContainerLabelFilter("=prod"))
        let labels = ["env": "prod", "sandbox": ""]
        XCTAssertTrue(ContainerLabelFilter.matches(labels, all: [.presence(key: "sandbox"), .exact(key: "env", value: "prod")]))
        XCTAssertFalse(ContainerLabelFilter.matches(labels, all: [.exact(key: "env", value: "pro")]))
        XCTAssertFalse(ContainerLabelFilter.matches(labels, all: [.exact(key: "env", value: "prod.*")]))
        XCTAssertFalse(ContainerLabelFilter.matches(labels, all: [.presence(key: "tier")]))
        XCTAssertEqual(ContainerLabelFilter.query("label:env=prod label:sandbox"), [.exact(key: "env", value: "prod"), .presence(key: "sandbox")])
        XCTAssertEqual(ContainerLabelFilter.query("container ls -a -l sandbox --label=env=prod"), [.presence(key: "sandbox"), .exact(key: "env", value: "prod")])
        XCTAssertNil(ContainerLabelFilter.query("nginx")); XCTAssertNil(ContainerLabelFilter.query("label:")); XCTAssertNil(ContainerLabelFilter.query("label:env web"))
        XCTAssertEqual(ContainerLabelFilter.listArguments([.exact(key: "env", value: "prod")]), ["list", "--all", "--label", "env=prod"])
        let labelQuery = try XCTUnwrap(SwitchboardCommandParser.parse("label:env=prod", context: .init()))
        XCTAssertEqual(labelQuery.action, .rawCLI(arguments: ["list", "--all", "--label", "env=prod"]))
        XCTAssertEqual(labelQuery.cliPreview, "container list --all --label env=prod")

        // volume create --opt journal=<mode>[:<size>]; none takes no size.
        var volume = VolumeOptions(); volume.name = "db"
        XCTAssertEqual(try volume.arguments(), ["volume", "create", "db"])
        volume.journalSize = "64m"; XCTAssertEqual(try volume.arguments(), ["volume", "create", "--opt", "journal=ordered:64m", "db"])
        volume.journal = .writeback; XCTAssertEqual(try volume.arguments(), ["volume", "create", "--opt", "journal=writeback:64m", "db"])
        volume.journal = .off; XCTAssertEqual(try volume.arguments(), ["volume", "create", "--opt", "journal=none", "db"])
        volume.journal = .journal; volume.journalSize = ""; XCTAssertEqual(volume.journalOption, "journal=journal")
        volume.journalSize = "lots"; XCTAssertNotNil(volume.problem)

        // network create --subnet: what vmnet accepts (VmnetSubnetRules).
        // Full-width digits, as a Chinese or Japanese input method types them.
        XCTAssertNotNil(NetworkOptions.subnetProblem("１９２.168.100.0/24")); XCTAssertNotNil(NetworkOptions.subnetProblem("192.168.100.²/24"))
        for good in ["192.168.100.0/24", "10.0.0.0/8", "172.16.4.0/30", "172.31.255.0/24", "192.168.100.5/24"] { XCTAssertNil(NetworkOptions.subnetProblem(good)) }
        for bad in ["192.168.100.0/31", "192.168.100.0/32", "8.8.8.0/24", "172.32.0.0/16", "0.0.0.0/0", "192.168.300.0/24", "192.168.1.0", "192.168.1.0/x"] {
            XCTAssertNotNil(NetworkOptions.subnetProblem(bad))
        }

        // build --debug and a builder started with debug (shim arguments carry --debug).
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("arca-debug-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        var build = BuildOptions(context: folder); build.tags = ["local/app:dev"]; build.debug = true
        XCTAssertEqual(try build.arguments(), ["build", "--progress", "plain", "--tag", "local/app:dev", "--debug", folder])
        let debugJSON = #"[{"configuration":{"id":"buildkit","image":{"reference":"b"},"initProcess":{"arguments":["--debug","--enable-qemu"]},"resources":{"cpus":2,"memoryInBytes":2147483648}},"id":"buildkit","status":{"networks":[{"ipv4Address":"192.168.64.9/24"}],"state":"running"}}]"#
        let debugBuilder = try XCTUnwrap(try BuilderStatus.parseJSON(debugJSON))
        XCTAssertTrue(debugBuilder.debug); XCTAssertEqual(debugBuilder.ip, "192.168.64.9"); XCTAssertTrue(debugBuilder.summary.hasSuffix("· debug"))

        // [build] debug in config.toml.
        XCTAssertTrue(BuilderDebugDefault.inUse(properties: #"{"build":{"cpus":2,"debug":true,"rosetta":true}}"#))
        XCTAssertFalse(BuilderDebugDefault.inUse(properties: #"{"build":{"cpus":2}}"#))
        XCTAssertNil(try BuilderDebugDefault.read(toml: ""))
        XCTAssertEqual(try BuilderDebugDefault.applied(true, to: ""), "[build]\ndebug = true\n")
        let toml = "[build]\ncpus = 4 # more\n\n[container.dns]\ndomain = \"test\"\n"
        let on = try BuilderDebugDefault.applied(true, to: toml)
        XCTAssertEqual(on, "[build]\ndebug = true\ncpus = 4 # more\n\n[container.dns]\ndomain = \"test\"\n")
        XCTAssertEqual(try BuilderDebugDefault.read(toml: on), true)
        XCTAssertEqual(try BuilderDebugDefault.applied(false, to: on), toml)
        XCTAssertEqual(try BuilderDebugDefault.read(toml: "[build]\ndebug = false\n"), false)
        XCTAssertEqual(try BuilderDebugDefault.applied(true, to: "[build]\ndebug = false # off\n"), "[build]\ndebug = true\n")
        XCTAssertNil(try BuilderDebugDefault.read(toml: "[container.dns]\ndebug = true\n"))
        XCTAssertThrowsError(try BuilderDebugDefault.read(toml: "build.debug = true\n"))
        XCTAssertThrowsError(try BuilderDebugDefault.read(toml: "build = { debug = true }\n"))
        XCTAssertThrowsError(try BuilderDebugDefault.applied(true, to: "[build]\ndebug = \"yes\"\n"))
        XCTAssertThrowsError(try BuilderDebugDefault.applied(true, to: "[build]\n\"debug\" = false\n"))
        XCTAssertThrowsError(try BuilderDebugDefault.read(toml: "[build]\n'debug' = true\n"))
    }
    func testContainerFiles() throws {
        XCTAssertEqual(ContainerFiles.parse("./\n../\nbin/\n.env\nApp.log\napp/\nmy file.txt\n").map(\.name), ["app", "bin", ".env", "App.log", "my file.txt"])
        XCTAssertEqual(ContainerFiles.parse("etc/\n").first?.isDirectory, true)
        XCTAssertEqual(ContainerFiles.listArguments(container: "web", path: "/etc"), ["exec", "web", "ls", "-1Ap", "/etc"])
        XCTAssertEqual(ContainerFiles.normalize("/var//log/../lib/./x/"), "/var/lib/x")
        XCTAssertEqual(ContainerFiles.normalize("/.."), "/"); XCTAssertNil(ContainerFiles.normalize("etc"))
        XCTAssertEqual(ContainerFiles.join("/", "etc"), "/etc"); XCTAssertEqual(ContainerFiles.join("/etc", "hosts"), "/etc/hosts")
        XCTAssertEqual(ContainerFiles.parent(of: "/etc/nginx"), "/etc"); XCTAssertEqual(ContainerFiles.parent(of: "/etc"), "/"); XCTAssertEqual(ContainerFiles.parent(of: "/"), "/")
        XCTAssertEqual(try ContainerFiles.downloadArguments(container: "web", path: "/etc/hosts", to: "/Users/me/Downloads"), ["copy", "web:/etc/hosts", "/Users/me/Downloads"])
        XCTAssertEqual(try ContainerFiles.uploadArguments("/Users/me/a.txt", container: "web", folder: "/tmp"), ["copy", "/Users/me/a.txt", "web:/tmp/"])
        XCTAssertEqual(try ContainerFiles.uploadArguments("/Users/me/a.txt", container: "web", folder: "/"), ["copy", "/Users/me/a.txt", "web:/"])
        XCTAssertThrowsError(try ContainerFiles.uploadArguments("/Users/me/a:b.txt", container: "web", folder: "/tmp"))
    }
    func testTextTablesAndResourceHelpers() {
        let table = TextTable.parse("NETWORK  STATE    SUBNET\ndefault  running  192.168.64.0/24\ndev-net  stopped\n")
        XCTAssertEqual(table?.columns, ["NETWORK", "STATE", "SUBNET"])
        XCTAssertEqual(table?.rows, [["default", "running", "192.168.64.0/24"], ["dev-net", "stopped", ""]])
        XCTAssertEqual(TextTable.parse("CONTAINER ID   IMAGE\nabc            nginx:alpine")?.columns, ["CONTAINER ID", "IMAGE"])
        XCTAssertEqual(TextTable.parse("NAME  STATE\n")?.rows.count, 0)
        XCTAssertNil(TextTable.parse("No machines found."))
        XCTAssertNil(TextTable.parse("NAME  STATE\nverylongname state"))
        XCTAssertNil(TextTable.parse(""))
        XCTAssertEqual(NativeOperation.named("network delete")?.example(naming: "dev net"), "'dev net'")
        XCTAssertEqual(NativeOperation.named("machine logs")?.example(naming: "box"), "-n 300 box")
        XCTAssertEqual(NativeOperation.named("cluster delete")?.example(naming: "lab"), "--name lab")
        XCTAssertEqual(JSONText.pretty(#"{"b":1,"a":[true]}"#), "{\n  \"a\" : [\n    true\n  ],\n  \"b\" : 1\n}")
        XCTAssertEqual(JSONText.pretty("not json"), "not json")
    }
    func testContainerFeatures() throws {
        // The CLI keeps DNS aliases with the attachment's options.
        let element = #"{"configuration":{"id":"gateway","image":{"reference":"nginx:latest"},"networks":[{"network":"default","options":{"aliases":["api.test",".gateway.test"],"hostname":"gateway.test."}}]},"status":{"networks":[{"hostname":"gateway.test.","ipv4Address":"192.168.64.5/24","ipv4Gateway":"192.168.64.1","network":"default"}],"state":"running"}}"#
        let network = try XCTUnwrap(try NativeParser.containers("[" + element + "]")[0].details?.networks.first)
        XCTAssertEqual(network.aliases, ["api.test", ".gateway.test"]); XCTAssertEqual(network.address, "192.168.64.5")
        // Aliases ride on --network, on the default network when none is chosen.
        var options = RunOptions(image: "nginx:latest"); options.aliases = ["api.test", " .gateway.test ", ""]
        let args = try options.arguments()
        XCTAssertEqual(zip(args, args.dropFirst()).first { $0.0 == "--network" }?.1, "default,alias=api.test,alias=.gateway.test")
        options.network = "dev-net"; XCTAssertTrue(try options.arguments().contains("dev-net,alias=api.test,alias=.gateway.test"))
        options.aliases = []; XCTAssertTrue(try options.arguments().contains("dev-net"))
        XCTAssertFalse(try RunOptions(image: "nginx").arguments().contains("--network"))
        for bad in ["*.gateway.test", "api.test,mac=02:42:ac:11:00:02", "a b", "..test", "api..test", "-api.test", "_svc.test", "svc_.test", String(repeating: "a", count: 64) + ".test"] {
            options.aliases = [bad]; XCTAssertNotNil(options.problem)
        }
        options.aliases = Array(repeating: "api.test", count: RunOptions.maxAliases + 1); XCTAssertNotNil(options.problem)
        options.aliases = ["api", "web.test.", "svc_a.test", String(repeating: "a", count: 63) + ".test"]; XCTAssertNil(options.problem)
        // image list (1.8.0): unreadable images are left out with a stderr warning each, and the exit status stays 0.
        let listing = #"[{"configuration":{"name":"nginx:alpine","descriptor":{"digest":"sha256:a"}},"variants":[]}]"#
        let warnings = #"skipping unreadable image: ["image": "docker.io/library/a:1", "error": "notFound"]"# + "\n"
            + #"skipping unreadable image: ["image": "docker.io/library/b:1", "error": "notFound"]"# + "\n"
        let partial = try NativeParser.imageListing(output: listing, errorOutput: warnings, status: 0)
        XCTAssertEqual(partial.rows.map(\.reference), ["nginx:alpine"]); XCTAssertEqual(partial.skipped, "2 images could not be read and are not listed.")
        XCTAssertNil(try NativeParser.imageListing(output: listing, errorOutput: "", status: 0).skipped)
        XCTAssertThrowsError(try NativeParser.imageListing(output: listing, errorOutput: "Error: internalError", status: 1))
        XCTAssertThrowsError(try NativeParser.imageListing(output: "", errorOutput: "XPC connection error", status: 1))
        // commit
        XCTAssertEqual(try ContainerCommit.arguments(container: "web", reference: "local/web:v2"), ["commit", "web", "local/web:v2"])
        XCTAssertEqual(ContainerCommit.suggestedReference(for: "Web"), "local/web:snapshot")
        for bad in ["", "local/web:", "--force", "a b", "web@sha256:abc"] { XCTAssertThrowsError(try ContainerCommit.arguments(container: "web", reference: bad)) }
    }
    func testKubernetesClusters() throws {
        var options = ClusterOptions()
        XCTAssertEqual(try options.arguments(), ["cluster", "create", "--name", "cluster-dev"])
        XCTAssertEqual(options.nodeNames, ["cluster-dev"])
        options.name = "lab"; options.workerGroups = [.init(count: 2)]; options.cpus = 4; options.memory = "8g"; options.network = .none; options.removeWhenStopped = true
        XCTAssertEqual(try options.arguments(), ["cluster", "create", "--name", "lab", "--workers", "2", "--cpus", "4", "--memory", "8g", "--cni", "NONE", "--rm"])
        // Repeated groups of differently sized workers, numbered across groups.
        options.sharedImageStore = true
        options.workerGroups = [.init(count: 2, cpus: 4, memory: "8g"), .init(count: 1, cpus: 2), .init(count: 1, memory: "6g"), .init(count: 3)]
        XCTAssertEqual(try options.arguments(), ["cluster", "create", "--name", "lab",
                                                 "--workers", "count=2,cpus=4,memory=8g", "--workers", "count=1,cpus=2", "--workers", "count=1,memory=6g", "--workers", "3",
                                                 "--cpus", "4", "--memory", "8g", "--shared-image-store", "--cni", "NONE", "--rm"])
        XCTAssertEqual(options.workers, 7)
        XCTAssertEqual(options.nodeNames.first, "lab"); XCTAssertEqual(options.nodeNames.last, "lab-worker-7")
        XCTAssertTrue(ClusterOptions.sharedImageStoreWarning.contains("hostPath"))
        options.workerGroups[1].memory = "bad"; XCTAssertNotNil(options.problem); options.workerGroups[1].memory = ""
        options.workerGroups[0].cpus = -1; XCTAssertNotNil(options.problem); options.workerGroups[0].cpus = 0
        options.workerGroups[0].count = 0; XCTAssertNotNil(options.problem)
        options.workerGroups = [.init(count: ClusterOptions.maxWorkers), .init(count: 1)]; XCTAssertNotNil(options.problem)
        options.workerGroups = []; options.sharedImageStore = false
        XCTAssertFalse(try options.arguments().contains("--workers"))
        options.network = .manifest; options.manifest = "/does/not/exist.yaml"; XCTAssertNotNil(options.problem)
        options.manifest = "relative.yaml"; XCTAssertNotNil(options.problem)
        options.network = .bundled; options.nodeImage = "kindest/node:v1.35.5"
        XCTAssertEqual(Array(try options.arguments().suffix(3)), ["--node-image", "kindest/node:v1.35.5", "--rm"])
        options.memory = "lots"; XCTAssertNotNil(options.problem); options.memory = ""
        options.name = "-x"; XCTAssertThrowsError(try options.arguments())
        // Every node name must be a valid container name: 2 to 63 characters, workers included.
        options.name = "a"; XCTAssertNotNil(options.problem)
        options.name = String(repeating: "c", count: 63); XCTAssertNil(options.problem)
        options.workerGroups = [.init(count: 1)]; XCTAssertNotNil(options.problem)
        options.name = String(repeating: "c", count: 54); XCTAssertNil(options.problem)
        options.workerGroups = [.init(count: 10)]; XCTAssertNotNil(options.problem)
        options.workerGroups = []; options.name = "lab"
        // `cluster list --nodes` (table) still carries each node's CPUs and memory, which the JSON does not.
        let nodesTable = """
        CLUSTER  NODE          ROLE                  STATE    CPUS  MEMORY  ADDR      PORTS
        dev      dev           control-plane         running  4     4 GB    10.0.0.1
        dev      dev-worker-1  worker                stopped  2     512 MB
        lab      lab           control-plane,worker  stopped
        """
        let parsedNodes = try XCTUnwrap(TextTable.parse(nodesTable))
        XCTAssertEqual(parsedNodes.columns, ["CLUSTER", "NODE", "ROLE", "STATE", "CPUS", "MEMORY", "ADDR", "PORTS"])
        XCTAssertEqual(parsedNodes.rows[2], ["lab", "lab", "control-plane,worker", "stopped", "", "", "", ""])
    }
    /// `cluster list --format json` as the 1.7 encoder writes it: `id`, the stored `configuration` and the derived `status`.
    func testClusterListJSON() throws {
        let json = #"""
        [{"configuration":{"cni":null,"creationDate":"2026-12-11T05:30:00Z","fqdn":"dev.test","kubernetesVersion":"v1.35.5","labels":{"team":"core"},
          "name":"dev","nodes":[{"kind":"linux","name":"dev","roles":["control-plane"]},{"kind":"linux","name":"dev-worker-1","roles":["worker"]},
          {"kind":"linux","name":"dev-worker-2","roles":["worker"]}],"remove":false,"sharedImageStore":true},"id":"dev",
          "status":{"nodes":[{"addresses":["192.168.64.5"],"name":"dev","ports":["53412->6443"],"status":"running"},
          {"name":"dev-worker-1","status":"running"},{"name":"dev-worker-2","status":"stopped"}],"state":"degraded"}},
         {"configuration":{"cni":"NONE","creationDate":"2026-12-10T01:00:00Z","kubernetesVersion":"v1.35.5","labels":{},"name":"solo",
          "nodes":[{"kind":"linux","name":"solo","roles":["control-plane","worker"]}],"remove":true,"sharedImageStore":false},"id":"solo",
          "status":{"nodes":[],"state":"stopped"}}]
        """#
        let clusters = try NativeParser.clusters(json)
        XCTAssertEqual(clusters.map(\.name), ["dev", "solo"])
        let dev = clusters[0]
        XCTAssertEqual(dev.state, .degraded); XCTAssertEqual(dev.stateText, "degraded (2 of 3 up)")
        XCTAssertEqual(dev.kubernetesVersion, "v1.35.5"); XCTAssertTrue(dev.sharedImageStore); XCTAssertNil(dev.cni)
        XCTAssertEqual(dev.controlPlane?.name, "dev"); XCTAssertEqual(dev.controlPlane?.addresses, ["192.168.64.5"])
        XCTAssertEqual(dev.controlPlane?.ports, ["53412->6443"])
        XCTAssertEqual(dev.nodes.filter { !$0.isControlPlane }.map(\.name), ["dev-worker-1", "dev-worker-2"])
        XCTAssertEqual(dev.nodes.filter { !$0.isControlPlane }.map(\.state), ["running", "stopped"])
        XCTAssertEqual(dev.labels, ["team": "core"]); XCTAssertNotNil(dev.created)
        let solo = clusters[1]
        // The cluster service lists every configured node (a missing container as `stopped`), but a node absent from
        // status still counts as stopped.
        XCTAssertEqual(solo.stateText, "stopped"); XCTAssertEqual(solo.nodes.map(\.state), ["stopped"])
        XCTAssertEqual(solo.controlPlane?.roleText, "control-plane,worker"); XCTAssertEqual(solo.nodes.count, 1)
        XCTAssertEqual(solo.cni, "NONE"); XCTAssertTrue(solo.removeWhenStopped)
        XCTAssertEqual(try NativeParser.clusters("[]"), [])
        XCTAssertThrowsError(try NativeParser.clusters("{}"))
        XCTAssertThrowsError(try NativeParser.clusters(#"[{"configuration":{"name":"x","nodes":[]},"status":{"state":"paused","nodes":[]}}]"#))
    }
    /// `[container.dns]` in config.toml: read back, written without touching other lines, and refused when spelled another way.
    func testContainerDNSDefaults() throws {
        let file = ContainerDNSDefaults.configFile(environment: [:], home: "/Users/me")
        XCTAssertEqual(file.path, "/Users/me/.config/container/config.toml")
        XCTAssertEqual(ContainerDNSDefaults.configFile(environment: ["XDG_CONFIG_HOME": "/tmp/xdg"], home: "/Users/me").path, "/tmp/xdg/container/config.toml")
        let properties = #"{"container":{"cpus":4,"dns":{"domain":"corp.local","nameservers":["1.1.1.1"],"options":["ndots:2"]},"memory":"1gb"},"dns":{}}"#
        XCTAssertEqual(ContainerDNSDefaults.inUse(properties: properties), ContainerDNSDefaults(domain: "corp.local", nameservers: ["1.1.1.1"], options: ["ndots:2"]))
        XCTAssertTrue(ContainerDNSDefaults.inUse(properties: #"{"container":{"cpus":4}}"#).isEmpty)

        let original = """
        # my settings
        [container]
        cpus = 4

        [dns]
        domain = "test"
        """
        XCTAssertNil(try ContainerDNSDefaults.read(toml: original))
        var dns = ContainerDNSDefaults(domain: "corp.local", nameservers: ["1.1.1.1", "2606:4700:4700::1111"], searchDomains: ["corp.local", "lab.corp.local"], options: ["ndots:2", "timeout:1"])
        XCTAssertNil(dns.problem)
        let written = try dns.applied(to: original)
        XCTAssertTrue(written.hasPrefix(original + "\n\n[container.dns]\n"))
        XCTAssertTrue(written.contains(#"nameservers = ["1.1.1.1", "2606:4700:4700::1111"]"#))
        XCTAssertEqual(try ContainerDNSDefaults.read(toml: written), dns)
        // Rewriting replaces only the section, and keeps what follows it.
        let followed = written + "[registry]\ndomain = \"docker.io\"\n"
        dns.nameservers = ["9.9.9.9"]; dns.options = []
        let rewritten = try dns.applied(to: followed)
        XCTAssertEqual(try ContainerDNSDefaults.read(toml: rewritten), dns)
        XCTAssertTrue(rewritten.hasPrefix(original)); XCTAssertTrue(rewritten.hasSuffix("[registry]\ndomain = \"docker.io\"\n"))
        XCTAssertFalse(rewritten.contains("options"))
        // Clearing every value removes the section.
        let cleared = try ContainerDNSDefaults().applied(to: rewritten)
        XCTAssertNil(try ContainerDNSDefaults.read(toml: cleared)); XCTAssertTrue(cleared.contains("[registry]")); XCTAssertTrue(cleared.hasPrefix(original))
        XCTAssertEqual(try ContainerDNSDefaults(domain: "a.test").applied(to: ""), "[container.dns]\ndomain = \"a.test\"\n")
        // Comments, single quotes and spacing that Arca can read back.
        XCTAssertEqual(try ContainerDNSDefaults.read(toml: "[ container.dns ] # defaults\ndomain = 'x.test' # here\nsearchDomains = [ ]\n"), ContainerDNSDefaults(domain: "x.test"))
        // What Arca cannot write back safely is refused rather than rewritten.
        XCTAssertThrowsError(try ContainerDNSDefaults.read(toml: "[container.dns]\nnameservers = [\n  \"1.1.1.1\",\n]\n"))
        XCTAssertThrowsError(try ContainerDNSDefaults.read(toml: "[container.dns]\nfuture = 1\n"))
        XCTAssertThrowsError(try dns.applied(to: "[container]\ndns = { domain = \"x\" }\n"))
        XCTAssertThrowsError(try dns.applied(to: "[container]\ndns.domain = \"x\"\n"))
        XCTAssertThrowsError(try dns.applied(to: "container.dns.domain = \"x\"\n"))
        XCTAssertNoThrow(try dns.applied(to: "[dns]\ndomain = \"x\"\n"))
        // Values are checked before anything is written; quotes and newlines never reach the file.
        XCTAssertNotNil(ContainerDNSDefaults(domain: "bad domain").problem)
        XCTAssertNotNil(ContainerDNSDefaults(nameservers: ["1.1.1"]).problem)
        XCTAssertNotNil(ContainerDNSDefaults(nameservers: ["300.1.1.1"]).problem)
        XCTAssertNotNil(ContainerDNSDefaults(searchDomains: ["a\"b"]).problem)
        XCTAssertNotNil(ContainerDNSDefaults(options: ["ndots:2\n[x]"]).problem)
        XCTAssertThrowsError(try ContainerDNSDefaults(domain: "a\"]").applied(to: ""))
    }
    func testReleaseVersions() throws {
        XCTAssertEqual(ReleaseVersion.minimumSupported, "1.8.0")
        XCTAssertTrue(ReleaseVersion.isSupported("1.8.0")); XCTAssertTrue(ReleaseVersion.isSupported("1.8.1")); XCTAssertTrue(ReleaseVersion.isSupported("2.0"))
        XCTAssertFalse(ReleaseVersion.isSupported("1.7.1")); XCTAssertFalse(ReleaseVersion.isSupported("1.7.0")); XCTAssertFalse(ReleaseVersion.isSupported("1.6.1"))
        XCTAssertEqual(ReleaseVersion.cli("container CLI version 1.6.0 (build: release, commit: ca4884f)"), "1.6.0")
        XCTAssertEqual(ReleaseVersion.cli("container CLI version v1.10.2 (build: debug)"), "1.10.2")
        XCTAssertNil(ReleaseVersion.cli("command not found"))
        XCTAssertTrue(ReleaseVersion.isNewer("1.6.0", than: "1.5.0")); XCTAssertTrue(ReleaseVersion.isNewer("1.10.0", than: "1.9.2"))
        XCTAssertTrue(ReleaseVersion.isNewer("1.6.1", than: "1.6")); XCTAssertTrue(ReleaseVersion.isNewer("v2.0.0", than: "1.99"))
        XCTAssertFalse(ReleaseVersion.isNewer("1.6.0", than: "1.6.0")); XCTAssertFalse(ReleaseVersion.isNewer("1.6", than: "1.6.0"))
        XCTAssertFalse(ReleaseVersion.isNewer("1.5.0", than: "1.6.0"))
        XCTAssertEqual(ReleaseVersion.notes("1.6.0").absoluteString, "https://github.com/apple/container/releases/tag/1.6.0")
        // Homebrew links its bin into the Cellar; the official installer puts a plain file in /usr/local/bin.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("arca-brew-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let cellar = root.appendingPathComponent("Cellar/container/1.6.0/bin"), bin = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: cellar, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        _ = FileManager.default.createFile(atPath: cellar.appendingPathComponent("container").path, contents: Data())
        _ = FileManager.default.createFile(atPath: bin.appendingPathComponent("plain").path, contents: Data())
        try FileManager.default.createSymbolicLink(atPath: bin.appendingPathComponent("container").path, withDestinationPath: "../Cellar/container/1.6.0/bin/container")
        XCTAssertTrue(ReleaseVersion.managedByHomebrew(bin.appendingPathComponent("container").path))
        XCTAssertFalse(ReleaseVersion.managedByHomebrew(bin.appendingPathComponent("plain").path))
        // Apple's package replaces only /usr/local/bin/container; a copy elsewhere stays as it is.
        XCTAssertTrue(ReleaseVersion.installedByPackage("/usr/local/bin/container") && ReleaseVersion.installedByPackage("/usr/local/bin/../bin/container"))
        XCTAssertFalse(ReleaseVersion.installedByPackage("/opt/homebrew/bin/container") || ReleaseVersion.installedByPackage(bin.appendingPathComponent("plain").path))
        // Homebrew can lag a release; its formula says what `brew upgrade` would install.
        XCTAssertEqual(ReleaseVersion.homebrewStable(#"{"formulae":[{"name":"container","versions":{"stable":"1.5.0","head":null,"bottle":true}}],"casks":[]}"#), "1.5.0")
        XCTAssertNil(ReleaseVersion.homebrewStable(#"{"formulae":[],"casks":[]}"#)); XCTAssertNil(ReleaseVersion.homebrewStable("Error: No available formula"))
        XCTAssertTrue(ReleaseVersion.isMajorUpgrade("2.0.0", from: "1.6.0") && ReleaseVersion.isMajorUpgrade("1.0.0", from: "0.12.1"))
        XCTAssertFalse(ReleaseVersion.isMajorUpgrade("1.7.0", from: "1.6.0") || ReleaseVersion.isMajorUpgrade("1.6.0", from: "1.6.0"))
        // The last release found survives a relaunch, so the card does not wait a day to come back.
        let release = #"{"tag_name":"1.6.0","assets":[{"name":"container-1.6.0-installer-signed.pkg","size":42,"browser_download_url":"https://github.com/apple/container/releases/download/1.6.0/container-1.6.0-installer-signed.pkg"}]}"#
        let package = try XCTUnwrap(InstallerPackage.parse(release: Data(release.utf8)))
        XCTAssertEqual(try JSONDecoder().decode(InstallerPackage.self, from: try JSONEncoder().encode(package)), package)
        // Image names given by the user (tag, commit) never end in a separator.
        XCTAssertTrue(ImageReference.isNewName("registry.example.com:5000/team/app:1.0"))
        XCTAssertFalse(ImageReference.isNewName("team/app:") || ImageReference.isNewName("team/") || ImageReference.isNewName("app@sha256:abc"))
    }
    func testShellQuoteRoundTrip() async throws {
        let input = "a ' quote \" $HOME `false` $(false)\nsecond line"
        let result = try await Runner.checked(Command("/bin/sh", ["-c", "printf %s " + Command.quote(input)]))
        XCTAssertEqual(result, input)
        XCTAssertEqual(Command.quote("nginx:alpine"), "nginx:alpine")
        XCTAssertEqual(Command.quote(""), "''")
        XCTAssertEqual(Command.quote("=ls"), "'=ls'")
        XCTAssertEqual(Command("/usr/local/bin/container", ["run", "--env", "A=hello world"]).display, "/usr/local/bin/container run --env 'A=hello world'")
    }
    func testUpdateChecks() throws {
        // The build's own record.
        let sha = String(repeating: "0a1b2c3d", count: 5)
        let info: [String: Any] = [SourceBuild.commitKey: sha, SourceBuild.folderKey: "/Users/dev/arca", SourceBuild.modifiedKey: true]
        XCTAssertEqual(SourceBuild { info[$0] }, SourceBuild(commit: sha, folder: "/Users/dev/arca", modified: true))
        XCTAssertEqual(SourceBuild { info[$0] }?.shortCommit, "0a1b2c3")
        XCTAssertNil(SourceBuild { _ in nil })
        XCTAssertNil(SourceBuild { $0 == SourceBuild.commitKey ? "main...evil" : info[$0] })

        // GitHub's comparison: oldest commit first, only titles kept.
        let answer = #"{"status":"ahead","ahead_by":2,"behind_by":0,"total_commits":2,"commits":[{"sha":"1","commit":{"message":"Older (#1)\n\nBody"}},{"sha":"2","commit":{"message":"Newer (#2)"}}]}"#
        let update = try XCTUnwrap(SourceUpdate.parse(Data(answer.utf8), base: sha))
        XCTAssertEqual(update, SourceUpdate(base: sha, count: 2, changes: ["Newer (#2)", "Older (#1)"], diverged: false))
        XCTAssertEqual(update.summary, "2 new changes")
        XCTAssertEqual(try JSONDecoder().decode(SourceUpdate.self, from: JSONEncoder().encode(update)), update)
        XCTAssertEqual(SourceUpdate.compareAPI(base: sha).absoluteString, "https://api.github.com/repos/Alivers/arca/compare/\(sha)...main")
        XCTAssertEqual(SourceUpdate.parse(Data(#"{"status":"identical","ahead_by":0,"behind_by":0,"commits":[]}"#.utf8), base: sha)?.count, 0)
        XCTAssertEqual(SourceUpdate.parse(Data(#"{"status":"diverged","ahead_by":1,"behind_by":3,"commits":[]}"#.utf8), base: sha)?.diverged, true)
        XCTAssertNil(SourceUpdate.parse(Data(#"{"message":"Not Found","status":"404"}"#.utf8), base: sha))

        // The checkout: only a clean main.
        func problem(_ status: String) -> String? { SourceCheckout(status: status).map { $0.problem ?? "none" } }
        XCTAssertEqual(problem("## main...origin/main\n"), "none")
        XCTAssertEqual(problem("## main...origin/main [behind 4]\n"), "none")
        XCTAssertEqual(problem("## main\n"), "none")
        XCTAssertTrue(problem("## main...origin/main\n M README.md\n")?.contains("uncommitted") == true)
        XCTAssertTrue(problem("## claude/x.y...origin/claude/x.y\n")?.contains("is on claude/x.y") == true)
        XCTAssertTrue(problem("## HEAD (no branch)\n")?.contains("no branch") == true)
        XCTAssertNil(problem("fatal: not a git repository"))
        let git = SourceCheckout.gitEnvironment(["PATH": "/bin", "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "a.b", "GIT_CONFIG_VALUE_0": "c"])
        XCTAssertEqual(git["GIT_CONFIG_COUNT"], "3"); XCTAssertEqual(git["GIT_CONFIG_KEY_0"], "a.b"); XCTAssertEqual(git["PATH"], "/bin")
        XCTAssertEqual(git["GIT_CONFIG_KEY_1"], "url.https://github.com/Alivers/arca.git.insteadOf")
        XCTAssertEqual(git["GIT_CONFIG_VALUE_1"], "https://github.com/Alivers/arca.git")

        // Apple Container, with Homebrew behind the release.
        let latest = InstallerPackage(version: "1.10.0", url: URL(string: "https://github.com/apple/container/releases/download/1.10.0/c.pkg")!, size: 1)
        XCTAssertEqual(EngineUpdateState.of(installed: nil, latest: latest, homebrew: nil), .unknown)
        XCTAssertEqual(EngineUpdateState.of(installed: "1.8.0", latest: nil, homebrew: nil), .unknown)
        XCTAssertEqual(EngineUpdateState.of(installed: "1.10.0", latest: latest, homebrew: "1.8.0"), .upToDate)
        XCTAssertEqual(EngineUpdateState.of(installed: "1.8.0", latest: latest, homebrew: nil), .available(latest))
        XCTAssertEqual(EngineUpdateState.of(installed: "1.8.0", latest: latest, homebrew: "1.10.0"), .available(latest))
        XCTAssertEqual(EngineUpdateState.of(installed: "1.8.0", latest: latest, homebrew: "1.8.0"), .waitingForHomebrew(version: "1.10.0", homebrew: "1.8.0"))
        var older = latest; older.version = "1.9.0"
        XCTAssertEqual(EngineUpdateState.of(installed: "1.8.0", latest: latest, homebrew: "1.9.0"), .available(older))
        XCTAssertEqual(HomebrewFormula.stable(Data(#"{"name":"container","full_name":"container","versions":{"stable":"1.8.0","head":"HEAD","bottle":true}}"#.utf8)), "1.8.0")
        XCTAssertNil(HomebrewFormula.stable(Data(#"{"name":"other","versions":{"stable":"1.8.0"}}"#.utf8)))

        // The builder follows the engine's [build] image.
        let image = "ghcr.io/apple/container-builder-shim/builder:0.13.3"
        XCTAssertEqual(BuilderImage.configured(properties: #"{"build":{"image":"\#(image)","debug":false}}"#), image)
        XCTAssertNil(BuilderImage.configured(properties: #"{"build":{}}"#))
        XCTAssertFalse(BuilderImage.isOutdated(BuilderStatus(image: image), configured: image))
        XCTAssertTrue(BuilderImage.isOutdated(BuilderStatus(image: "ghcr.io/apple/container-builder-shim/builder:0.12.0"), configured: image))
        XCTAssertFalse(BuilderImage.isOutdated(nil, configured: image)); XCTAssertFalse(BuilderImage.isOutdated(BuilderStatus(image: image), configured: nil))
        XCTAssertEqual(BuilderImage.version(image), "0.13.3")
        XCTAssertEqual(BuilderImage.version("localhost:5000/builder"), "latest")
        XCTAssertEqual(BuilderImage.version("ghcr.io/x/builder@sha256:0123456789abcdef"), "0123456789ab")

        let now = Date(timeIntervalSince1970: 1_000_000)
        func due(check: TimeInterval, attempt: TimeInterval) -> Bool {
            UpdateSchedule.isDue(now: now, lastCheck: now - check, lastAttempt: now - attempt)
        }
        XCTAssertTrue(UpdateSchedule.isDue(now: now, lastCheck: .distantPast, lastAttempt: .distantPast))
        XCTAssertTrue(due(check: 90_000, attempt: 90_000)); XCTAssertFalse(due(check: 80_000, attempt: 80_000))
        XCTAssertFalse(due(check: 90_000, attempt: 600)); XCTAssertTrue(due(check: -500, attempt: -500))
    }

    func testInstallerPackageComesFromOfficialReleases() {
        func asset(_ owner: String, _ name: String, scheme: String = "https", size: Int = 1) -> String {
            #"{"name":"\#(name)","browser_download_url":"\#(scheme)://github.com/\#(owner)/container/releases/download/1.5.0/\#(name)","size":\#(size)}"#
        }
        func release(_ assets: [String]) -> Data { Data((#"{"tag_name":"1.5.0","assets":["# + assets.joined(separator: ",") + "]}").utf8) }
        let package = InstallerPackage.parse(release: release([
            asset("someone", "container-1.5.0-installer-signed.pkg"),
            asset("apple", "container-1.5.0-installer-unsigned.pkg"),
            asset("apple", "container-1.5.0-installer-signed.pkg", size: 42),
            asset("apple", "container-1.5.0.zip")]))
        XCTAssertEqual(package?.fileName, "container-1.5.0-installer-signed.pkg")
        XCTAssertEqual(package?.version, "1.5.0"); XCTAssertEqual(package?.size, 42)
        XCTAssertEqual(InstallerPackage.parse(release: release([asset("apple", "container-1.5.0-installer-unsigned.pkg")]))?.fileName, "container-1.5.0-installer-unsigned.pkg")
        XCTAssertNil(InstallerPackage.parse(release: release([asset("someone", "container.pkg")])))
        XCTAssertNil(InstallerPackage.parse(release: release([asset("apple", "container.pkg", scheme: "http")])))
        XCTAssertNil(InstallerPackage.parse(release: Data(#"{"message":"API rate limit exceeded"}"#.utf8)))
    }
    func testArcaUpdatesComeFromOwnSignedReleases() {
        // Semantic versions: release candidates come before their release, numbers compare as numbers.
        let ordered = ["0.4.0", "1.0.0-alpha", "1.0.0-rc.1", "1.0.0-rc.2", "1.0.0-rc.10", "1.0.0", "1.0.1", "1.10.0"].map { AppVersion($0)! }
        XCTAssertEqual(ordered, ordered.sorted())
        XCTAssertEqual(AppVersion("v1.0.0-rc.1")?.description, "1.0.0-rc.1")
        XCTAssertEqual(AppVersion("1.0.0-rc.1")?.marketing, "1.0.0")
        XCTAssertEqual(AppVersion("1.0.0+build.5"), AppVersion("1.0.0"))
        XCTAssertTrue(AppVersion("1.0.0-rc.1")!.isPrerelease); XCTAssertFalse(AppVersion("1.0.0")!.isPrerelease)
        for bad in ["1.0", "1.0.0.0", "1.0.0-", "1.0.0-rc..1", "a.b.c", "1.0.0-rc/1", "", "１.0.0"] { XCTAssertNil(AppVersion(bad)) }

        func asset(_ name: String, owner: String = "Alivers", repo: String = "arca", scheme: String = "https", tag: String, digest: String? = nil) -> String {
            let d = digest.map { #","digest":"\#($0)""# } ?? ""
            return #"{"name":"\#(name)","browser_download_url":"\#(scheme)://github.com/\#(owner)/\#(repo)/releases/download/\#(tag)/\#(name)","size":7\#(d)}"#
        }
        func release(_ tag: String, prerelease: Bool = false, draft: Bool = false, assets: [String]) -> String {
            #"{"tag_name":"\#(tag)","draft":\#(draft),"prerelease":\#(prerelease),"html_url":"https://github.com/Alivers/arca/releases/tag/\#(tag)","body":"Notes for \#(tag)","assets":["# + assets.joined(separator: ",") + "]}"
        }
        let sha = String(repeating: "ab", count: 32)
        let json = Data(("[" + [
            release("v1.1.0", draft: true, assets: [asset("Arca-1.1.0.zip", tag: "v1.1.0")]),
            release("v1.0.1-rc.1", prerelease: true, assets: [asset("Arca-1.0.1-rc.1.zip", tag: "v1.0.1-rc.1")]),
            release("v1.0.0", assets: [asset("Arca-1.0.0.zip", tag: "v1.0.0", digest: "sha256:" + sha.uppercased()), asset("Arca-1.0.0.dmg", tag: "v1.0.0")]),
            release("v0.9.9", assets: [asset("Arca-0.9.9.zip", owner: "someone", tag: "v0.9.9")]),
            release("nightly", assets: [asset("Arca-nightly.zip", tag: "nightly")]),
            release("v1.0.0-rc.2", prerelease: true, assets: [asset("Arca-1.0.0-rc.2.zip", scheme: "http", tag: "v1.0.0-rc.2")]),
            release("v1.0.0-rc.1", prerelease: true, assets: [asset("Arca-1.0.0-rc.1.dmg", tag: "v1.0.0-rc.1")]),
        ].joined(separator: ",") + "]").utf8)
        // Drafts, other repositories, plain HTTP, non-version tags and releases without the zip never count.
        XCTAssertEqual(AppRelease.candidates(in: json).map(\.version), ["1.0.1-rc.1", "1.0.0"])
        let stable = AppRelease.newest(in: json, after: AppVersion("1.0.0-rc.1")!, includePrereleases: false)
        XCTAssertEqual(stable?.version, "1.0.0"); XCTAssertEqual(stable?.archiveSHA256, sha)
        XCTAssertEqual(stable?.diskImage?.lastPathComponent, "Arca-1.0.0.dmg"); XCTAssertEqual(stable?.notes, "Notes for v1.0.0")
        XCTAssertEqual(AppRelease.newest(in: json, after: AppVersion("1.0.0-rc.1")!, includePrereleases: true)?.version, "1.0.1-rc.1")
        XCTAssertNil(AppRelease.newest(in: json, after: AppVersion("1.0.1-rc.1")!, includePrereleases: true))
        XCTAssertNil(AppRelease.newest(in: json, after: AppVersion("1.0.0")!, includePrereleases: false))
        XCTAssertNil(AppRelease.newest(in: Data(#"{"message":"API rate limit exceeded"}"#.utf8), after: AppVersion("0.4.0")!, includePrereleases: true))

        // How a copy updates: source builds never; Homebrew's cask through brew; translocated or read-only copies by hand.
        let nothing: (String) -> Bool = { _ in false }, everything: (String) -> Bool = { _ in true }
        XCTAssertEqual(AppUpdateRoute.of(distribution: "source", appPath: "/Applications/Arca.app", exists: everything, brew: "/opt/homebrew/bin/brew", writable: everything), .source)
        XCTAssertEqual(AppUpdateRoute.of(distribution: nil, appPath: "/Applications/Arca.app", exists: nothing, brew: nil, writable: everything), .source)
        XCTAssertEqual(AppUpdateRoute.of(distribution: "release", appPath: "/Applications/Arca.app", exists: { $0 == "/opt/homebrew/Caskroom/arca" }, brew: "/opt/homebrew/bin/brew", writable: everything), .homebrew(brew: "/opt/homebrew/bin/brew"))
        XCTAssertEqual(AppUpdateRoute.of(distribution: "release", appPath: "/Applications/Arca.app", exists: nothing, brew: "/opt/homebrew/bin/brew", writable: everything), .inPlace)
        XCTAssertEqual(AppUpdateRoute.of(distribution: "release", appPath: "/Users/me/Apps/Arca.app", exists: everything, brew: "/opt/homebrew/bin/brew", writable: everything), .inPlace)
        if case .manual = AppUpdateRoute.of(distribution: "release", appPath: "/private/var/folders/x/AppTranslocation/ABC/d/Arca.app", exists: nothing, brew: nil, writable: everything) {} else { XCTFail("translocated copies update by hand") }
        if case .manual = AppUpdateRoute.of(distribution: "release", appPath: "/Applications/Arca.app", exists: nothing, brew: nil, writable: nothing) {} else { XCTFail("read-only folders update by hand") }
        if case .manual = AppUpdateRoute.of(distribution: "release", appPath: "/Applications/Arca.app", exists: everything, brew: nil, writable: everything) {} else { XCTFail("a cask without brew updates by hand") }
        // An ad-hoc signed DMG checks releases but never replaces itself: there is no signature to check a download against.
        XCTAssertTrue(AppUpdateRoute.isPackaged("unsigned")); XCTAssertTrue(AppUpdateRoute.isPackaged("release"))
        XCTAssertFalse(AppUpdateRoute.isPackaged("source")); XCTAssertFalse(AppUpdateRoute.isPackaged(nil))
        if case .manual = AppUpdateRoute.of(distribution: "unsigned", appPath: "/Applications/Arca.app", exists: nothing, brew: nil, writable: everything) {} else { XCTFail("unsigned copies update by hand") }
        if case .manual = AppUpdateRoute.of(distribution: "unsigned", appPath: "/Applications/Arca.app", exists: everything, brew: "/opt/homebrew/bin/brew", writable: everything) {} else { XCTFail("unsigned copies update by hand") }

        // The zip is listed before it is unpacked: only Arca.app (and ditto's __MACOSX), no traversal, no links.
        let goodNames = "Arca.app/\nArca.app/Contents/\nArca.app/Contents/Info.plist\nArca.app/Contents/MacOS/Arca\n__MACOSX/Arca.app/._Contents\n"
        let goodListing = "Archive:  Arca-1.0.0.zip\nZip file size: 9 bytes, number of entries: 4\ndrwxr-xr-x  2.1 unx        0 bx stor 26-Dec-21 10:00 Arca.app/\n-rw-r--r--  2.1 unx     1234 bX defN 26-Dec-21 10:00 Arca.app/Contents/Info.plist\n4 files, 1234 bytes uncompressed\n"
        XCTAssertNil(AppUpdateArchive.problem(names: goodNames, listing: goodListing))
        XCTAssertNotNil(AppUpdateArchive.problem(names: "", listing: ""))
        for bad in ["Arca.app/../../Library/LaunchAgents/x.plist", "/etc/hosts", "Other.app/Contents/Info.plist", "Arca.app", "evil", "Arca.app\\..\\x"] {
            XCTAssertNotNil(AppUpdateArchive.problem(names: goodNames + bad + "\n", listing: goodListing))
        }
        XCTAssertNotNil(AppUpdateArchive.problem(names: goodNames, listing: goodListing + "lrwxr-xr-x  2.1 unx       12 bX stor 26-Dec-21 10:00 Arca.app/Contents/link\n"))
        XCTAssertTrue(AppUpdateArchive.notarized(spctlOutput: "/tmp/Arca.app: accepted\nsource=Notarized Developer ID\norigin=Developer ID Application: Someone (ABCDE12345)\n"))
        XCTAssertFalse(AppUpdateArchive.notarized(spctlOutput: "/tmp/Arca.app: accepted\noverride=security disabled\n"))
        XCTAssertFalse(AppUpdateArchive.notarized(spctlOutput: "/tmp/Arca.app: accepted\nsource=Developer ID\n"))
        XCTAssertEqual(AppUpdateRoute.caskName, "alivers/arca/arca")
    }
    func testTerminalScriptQuotesEveryPart() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("arca it's \(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let line = TerminalScript.shellLine(Command("/bin/sh", ["-c", #"pwd; printf %s "$1""#, "sh", #"a "b" $HOME"#], directory: directory))
        XCTAssertEqual(try await Runner.checked(Command("/bin/sh", ["-c", line])), directory + "\n" + #"a "b" $HOME"#)
        XCTAssertTrue(TerminalScript.shellLine(Command("/bin/echo", ["x"]), admin: true).hasPrefix("sudo /bin/echo"))
        let script = TerminalScript.appleScript(Command("/bin/echo", [#"say "hi" \ there"#]))
        XCTAssertTrue(script.contains(#"do script "/bin/echo 'say \"hi\" \\ there'""#))
    }
    func testLargeStdoutAndStderrDoNotDeadlock() async throws {
        let result = try await Runner.run(Command("/bin/sh", ["-c", "i=0; while [ $i -lt 15000 ]; do echo stdout-data; echo stderr-data >&2; i=$((i+1)); done"]), timeout: 10)
        XCTAssertEqual(result.status, 0)
        XCTAssertGreaterThan(result.output.count, 100_000)
        XCTAssertGreaterThan(result.errorOutput.count, 100_000)
    }
    func testOutputStreamsWhileRunning() async throws {
        let chunks = Chunks()
        let result = try await Runner.run(Command("/bin/sh", ["-c", "echo first; sleep 0.6; printf second"]), timeout: 10) { chunks.append($0) }
        XCTAssertEqual(chunks.all.joined(), "first\nsecond")
        XCTAssertGreaterThan(chunks.all.count, 1)
        XCTAssertEqual(result.output, "first\nsecond")
    }
    func testOversizedOutputStopsEarly() async throws {
        let start = Date()
        do { _ = try await Runner.run(Command("/bin/sh", ["-c", "while :; do echo arca-arca-arca-arca-arca-arca; done"]), timeout: 60); XCTFail("must stop") }
        catch { XCTAssertTrue(error.localizedDescription.contains("2 MB")) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 30)
    }
    func testOutputLimitCanBeRaised() async throws {
        do { _ = try await Runner.run(Command("/bin/sh", ["-c", "head -c 4096 /dev/zero"]), timeout: 10, outputLimit: 1024); XCTFail("must stop") }
        catch { XCTAssertTrue(error.localizedDescription.contains("1 KB")) }
        let result = try await Runner.run(Command("/bin/sh", ["-c", "head -c 3000000 /dev/zero"]), timeout: 20, outputLimit: 8 * 1_048_576)
        XCTAssertEqual(result.status, 0)
    }
    func testNonzeroExitIsReported() async throws {
        do { _ = try await Runner.checked(Command("/bin/sh", ["-c", "echo backend-error >&2; exit 7"])); XCTFail("must throw") }
        catch { XCTAssertTrue(error.localizedDescription.contains("backend-error")) }
    }
    func testTimeoutTerminatesProcess() async throws {
        let start = Date()
        do { _ = try await Runner.checked(Command("/bin/sleep", ["10"]), timeout: 0.15); XCTFail("must time out") }
        catch { XCTAssertTrue(error.localizedDescription.contains("timed out")) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }
    func testCancellationTerminatesProcess() async throws {
        let start = Date()
        let task = Task { try await Runner.checked(Command("/bin/sleep", ["10"])) }
        try await Task.sleep(for: .milliseconds(100)); task.cancel()
        do { _ = try await task.value; XCTFail("must cancel") }
        catch { XCTAssertTrue(error.localizedDescription.contains("canceled")) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)

        // A script's own child ends with it when the command asks for that, also one in a process group of its own
        // (`set -m`), as swift build starts its compilers.
        #if canImport(Darwin)
        let setups = ["", "set -m; "]
        #else
        let setups = [""]
        #endif
        for setup in setups {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("arca-child-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            var script = Command("/bin/bash", ["-c", setup + "sleep 20 & echo $! > \"$1\"; wait", "bash", file.path])
            script.stopsChildren = true
            let build = Task { [script] in try await Runner.checked(script) }
            var child: pid_t?
            for _ in 0..<100 where child == nil {
                try await Task.sleep(for: .milliseconds(20))
                child = (try? String(contentsOf: file, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
            let pid = try XCTUnwrap(child)
            XCTAssertEqual(kill(pid, 0), 0)
            if !setup.isEmpty { XCTAssertEqual(getpgid(pid), pid) }
            build.cancel()
            _ = try? await build.value
            // Gone, or on Linux without an init process a zombie nobody reaps.
            let state = (try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8)) ?? ""
            XCTAssertTrue(kill(pid, 0) != 0 || state.contains(") Z "))
        }
    }
    func testTopologyAgentContextJSON() {
        var pgDetails = ContainerDetails()
        pgDetails.labels = ["com.example.role": "database"]
        pgDetails.networks = [ContainerDetails.Network(name: "net-mesh-0", address: "192.168.64.5")]
        pgDetails.mounts = [ContainerDetails.Mount(kind: "volume", source: "vol-pgdata", destination: "/var/lib/pg", readOnly: false)]
        let pg = ContainerRow(id: "postgres-17", name: "postgres-17", image: "postgres:17", state: "running", status: "2 CPU",
                              ports: "5432 -> 5432", portMappings: [PortMapping(hostPort: 5432, containerPort: 5432)], details: pgDetails)

        var sbDetails = ContainerDetails()
        sbDetails.labels = ["arca.actor": "agent", "arca.agent": "claude-code",
                            "arca.session": "#42", "arca.ttl": "15m"]
        sbDetails.networks = [ContainerDetails.Network(name: "net-mesh-0", address: "192.168.64.9")]
        sbDetails.mounts = [
            ContainerDetails.Mount(kind: "volume", source: "vol-pgdata", destination: "/data", readOnly: false),
            ContainerDetails.Mount(kind: "bind", source: "/Users/me/ro-fixture", destination: "/fixtures", readOnly: true)
        ]
        let sandbox = ContainerRow(id: "sandbox-eval-04", name: "sandbox-eval-04", image: "python:3.13-slim", state: "running", status: "2 CPU",
                                   ports: "8080 -> 8000", portMappings: [PortMapping(hostPort: 8080, containerPort: 8000)], details: sbDetails)

        let graph = TopologyGraph.build(containers: [pg, sandbox])
        // Single-container agent context JSON export includes deterministic schema, actor, lease, logs tail, and shared neighbors.
        let json = graph.agentContextJSON(for: "sandbox-eval-04", recentLogs: "line1\nline2")
        XCTAssertTrue(json.contains("\"schema\" : \"arca.context.v1\""))
        XCTAssertTrue(json.contains("\"actor\" : \"agent\""))
        XCTAssertTrue(json.contains("\"agent\" : \"claude-code\""))
        XCTAssertTrue(json.contains("\"session\" : \"#42\""))
        XCTAssertFalse(json.contains("takenOver"))
        XCTAssertTrue(json.contains("\"postgres-17\""))
        XCTAssertTrue(json.contains("\"line2\""))

        // Full-graph export (nil containerID) includes containers, resources, and all four edge kinds.
        let allJSON = graph.agentContextJSON(for: nil)
        XCTAssertTrue(allJSON.contains("\"schema\" : \"arca.context.v1\""))
        XCTAssertTrue(allJSON.contains("\"kind\" : \"ingress\""))
        XCTAssertTrue(allJSON.contains("\"kind\" : \"network\""))
        XCTAssertTrue(allJSON.contains("\"kind\" : \"volumeRW\""))
        XCTAssertTrue(allJSON.contains("\"kind\" : \"mountRO\""))

        // Plain containers whose names happen to contain "agent" stay human unless labeled.
        let plainAgentNamed = ContainerRow(id: "grafana-agent", name: "grafana-agent", image: "grafana/agent:latest",
                                           state: "running", status: "1 CPU", ports: "", portMappings: [], details: ContainerDetails())
        XCTAssertTrue(TopologyGraph.build(containers: [plainAgentNamed]).agentContextJSON(for: "grafana-agent").contains("\"actor\" : \"human\""))

        // Lease detection by label: a positive `arca.ttl` alone marks an agent; zero, negative or malformed TTLs
        // don't; `arca.actor=human` wins over agent labels.
        func actor(_ labels: [String: String]) -> String? {
            var details = ContainerDetails(); details.labels = labels
            let row = ContainerRow(id: "x", name: "x", image: "alpine", state: "running", status: "", ports: "", details: details)
            let json = TopologyGraph.build(containers: [row]).agentContextJSON(for: "x")
            let root = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
            return (root?["container"] as? [String: Any])?["actor"] as? String
        }
        for ttl in ["15m", "900", " 2H ", "1d", "45s"] { XCTAssertEqual(actor(["arca.ttl": ttl]), "agent") }
        for ttl in ["0", "-5m", "bad", "5x", ""] { XCTAssertEqual(actor(["arca.ttl": ttl]), "human") }
        XCTAssertEqual(actor(["arca.agent": "codex"]), "agent")
        XCTAssertEqual(actor(["arca.actor": " Agent "]), "agent")
        XCTAssertEqual(actor(["arca.actor": "human", "arca.agent": "codex", "arca.ttl": "15m"]), "human")

        // Default bridge network attachments do not pollute sharedNeighbors.
        var defaultA = ContainerDetails(); defaultA.networks = [ContainerDetails.Network(name: "default", address: "192.168.64.2")]
        var defaultB = ContainerDetails(); defaultB.networks = [ContainerDetails.Network(name: "default", address: "192.168.64.3")]
        let defaultGraph = TopologyGraph.build(containers: [
            ContainerRow(id: "a", name: "a", image: "alpine", state: "running", status: "", ports: "", portMappings: [], details: defaultA),
            ContainerRow(id: "b", name: "b", image: "alpine", state: "running", status: "", ports: "", portMappings: [], details: defaultB)
        ])
        let defaultRoot = (try? JSONSerialization.jsonObject(with: Data(defaultGraph.agentContextJSON(for: "a").utf8))) as? [String: Any]
        let defaultNeighbors = (defaultRoot?["container"] as? [String: Any])?["sharedNeighbors"] as? [String]
        XCTAssertEqual(defaultNeighbors, [])
    }
    func testSwitchboardParsers() throws {
        let dfJSON = #"{"containers":{"active":1,"reclaimable":537321472,"sizeInBytes":537321472,"total":2},"images":{"active":1,"reclaimable":1530474496,"sizeInBytes":1949888512,"total":4},"volumes":{"active":1,"reclaimable":0,"sizeInBytes":1048576,"total":1}}"#
        let df = try SystemDiskUsage.parse(dfJSON)
        XCTAssertEqual(df.images.total, 4)
        XCTAssertEqual(df.reclaimableBytes, 537_321_472 + 1_530_474_496)
        XCTAssertEqual(SystemDiskUsage.formatCompact(1_530_474_496), "1.5G")
        XCTAssertEqual(SystemDiskUsage.formatCompact(537_321_472), "537M")
        XCTAssertEqual(SystemDiskUsage.formatCompact(0), "0 B")

        // cluster list --nodes (1.7.1 table): node resources by header name.
        let nodeTable = """
        CLUSTER  NODE              ROLE           STATE    CPUS  MEMORY  ADDR          PORTS
        dev      dev               control-plane  running  4     4 GB    192.168.66.2  6443
        dev      dev-worker-1      worker         stopped  2     2 GB
        """
        XCTAssertEqual(ClusterNodeSpecs.parse(nodeTable), ["dev": "4 CPU · 4 GB", "dev-worker-1": "2 CPU · 2 GB"])
        XCTAssertEqual(ClusterNodeSpecs.parse("CLUSTER  NODE  ROLE  STATE  CPUS  MEMORY  ADDR  PORTS\n"), [:])
        XCTAssertEqual(ClusterNodeSpecs.parse("not a table"), [:])

        let statusJSON = #"{"client":{"version":"1.7.1"},"host":{"architecture":"arm64","cpus":14,"operatingSystem":"Version 27.2.1"},"paths":{"appRoot":"/app","installRoot":"/opt/homebrew/"},"resources":{"containersRunning":1,"containersTotal":2,"images":4},"server":{"version":"1.7.1"},"status":"running"}"#
        let status = try SystemStatusInfo.parse(statusJSON)
        XCTAssertEqual(status.serverVersion, "1.7.1"); XCTAssertEqual(status.hostCPUs, 14)
        // What decides the engine start at launch: only an engine that isn't loaded counts as stopped (1.8.0 output).
        XCTAssertFalse(status.isStopped)
        XCTAssertTrue(try SystemStatusInfo.parse(#"{"status":"unregistered"}"#).isStopped)
        XCTAssertFalse(try SystemStatusInfo.parse(#"{"status":"not running"}"#).isStopped)

        let netJSON = #"[{"configuration":{"labels":{"com.apple.container.resource.role":"builtin"},"mode":"nat","name":"default"},"id":"default","status":{"ipv4Gateway":"192.168.64.1","ipv4Subnet":"192.168.64.0/24"}}]"#
        let nets = try NetworkRecord.parseJSON(netJSON)
        XCTAssertEqual(nets.count, 1); XCTAssertEqual(nets[0].subnet, "192.168.64.0/24"); XCTAssertTrue(nets[0].isBuiltin)

        let builderJSON = #"[{"configuration":{"id":"buildkit","image":{"reference":"ghcr.io/apple/container-builder-shim/builder:0.13.3"},"resources":{"cpus":2,"memoryInBytes":2147483648}},"id":"buildkit","status":{"networks":[],"state":"stopped"}}]"#
        let bld = try XCTUnwrap(try BuilderStatus.parseJSON(builderJSON))
        XCTAssertEqual(bld.id, "buildkit"); XCTAssertFalse(bld.running); XCTAssertEqual(bld.cpus, 2); XCTAssertFalse(bld.debug)

        let vols = try VolumeRecord.parseJSON(#"[{"name":"pgdata","driver":"local","sizeInBytes":1300000000},{"name":"cache","driver":"local","sizeInBytes":64000000}]"#)
        XCTAssertEqual(vols.map(\.name), ["pgdata", "cache"])
        XCTAssertEqual(vols[0].capacityBytes, 1_300_000_000)
        XCTAssertNil(vols[0].usedBytes)
        XCTAssertEqual(vols[0].usedLabel, "—")

        // Shapes printed by Apple Container 1.7.1 (`VolumeResource`, `PrintableMachine`, `RegistryResource`).
        let realVols = try VolumeRecord.parseJSON(#"[{"id":"pgdata","configuration":{"name":"pgdata","driver":"local","format":"ext4","source":"/vols/pgdata/volume.img","sizeInBytes":549755813888,"labels":{},"options":{}}}]"#)
        XCTAssertEqual(realVols.first?.name, "pgdata"); XCTAssertEqual(realVols.first?.capacityBytes, 549_755_813_888)
        XCTAssertEqual(realVols.first?.usedLabel, "—")
        XCTAssertEqual(realVols.first?.source, "/vols/pgdata/volume.img")
        let realVMs = try MachineRecord.parseJSON(#"[{"id":"arm-ci","status":"running","default":true,"ipAddress":"192.168.64.20/24","cpus":4,"memory":4294967296,"diskSize":34359738368,"createdDate":"2026-12-10T08:00:00Z"}]"#)
        XCTAssertEqual(realVMs.first?.name, "arm-ci"); XCTAssertEqual(realVMs.first?.running, true)
        XCTAssertEqual(realVMs.first?.ip, "192.168.64.20"); XCTAssertEqual(realVMs.first?.memory, "4.0G")
        XCTAssertEqual(realVMs.first?.isDefault, true)
        let realRegs = try RegistryRecord.parseJSON(#"[{"id":"ghcr.io","name":"ghcr.io","username":"aliver","creationDate":"2026-12-01T00:00:00Z","modificationDate":"2026-12-01T00:00:00Z","labels":{}}]"#)
        XCTAssertEqual(realRegs.first?.hostname, "ghcr.io"); XCTAssertEqual(realRegs.first?.username, "aliver")

        let dns = try DNSDomainRecord.parseJSON(#"["container.local"]"#)
        XCTAssertEqual(dns.first?.domain, "container.local")
    }
    func testSwitchboardTraceAndFaults() throws {
        var pgDetails = ContainerDetails()
        pgDetails.networks = [ContainerDetails.Network(name: "default", address: "192.168.64.12", aliases: ["db.container.local"])]
        pgDetails.mounts = [ContainerDetails.Mount(kind: "volume", source: "pgdata", destination: "/var/lib/postgresql/data", readOnly: false)]
        let pg = ContainerRow(id: "postgres", name: "postgres", image: "postgres:17", state: "running", status: "2 CPU", ports: "5432 → 5432",
                              portMappings: [PortMapping(hostPort: 5432, containerPort: 5432)], details: pgDetails)
        let stoppedCtr = ContainerRow(id: "redis", name: "redis", image: "redis:7", state: "stopped", status: "1 CPU", ports: "", details: ContainerDetails())
        let unknownCtr = ContainerRow(id: "worker", name: "worker", image: "web:dev", state: "unknown", status: "1 CPU", ports: "", details: ContainerDetails())

        let vols = [VolumeRecord(name: "pgdata", capacityBytes: 549_755_813_888, usedBytes: 1_300_000_000), VolumeRecord(name: "cache", capacityBytes: 549_755_813_888, usedBytes: 64_000_000)]
        let summaries = SwitchboardVolumeSummary.build(volumes: vols, containers: [pg])
        XCTAssertEqual(summaries[0].volume.name, "pgdata"); XCTAssertEqual(summaries[0].mountSummary, "rw → postgres")
        XCTAssertEqual(summaries[1].volume.name, "cache"); XCTAssertEqual(summaries[1].mountSummary, "unused · reclaimable")

        let imgs = [
            ImageRow(reference: "docker.io/library/postgres:17", repository: "docker.io/library/postgres", tag: "17", digest: "sha256:aaa", size: "438 MB"),
            ImageRow(reference: "docker.io/library/alpine:latest", repository: "docker.io/library/alpine", tag: "latest", digest: "sha256:bbb", size: "4 MB")
        ]
        let catalog = SwitchboardImageCatalog.build(images: imgs, containers: [pg], clusters: [], builder: nil)
        XCTAssertEqual(catalog.active.count, 1); XCTAssertEqual(catalog.unused.count, 1)

        let trace = SwitchboardTrace.compute(
            origin: .container("postgres"),
            containers: [pg],
            networks: [NetworkRecord(name: "default", subnet: "192.168.64.0/24", isBuiltin: true)],
            volumes: vols,
            images: imgs,
            clusters: [],
            machines: [],
            builder: nil,
            dnsDomains: [DNSDomainRecord(domain: "container.local")],
            registries: []
        )
        XCTAssertEqual(trace.relations[.volume("pgdata")], "mounts rw")
        XCTAssertEqual(trace.relations[.image("docker.io/library/postgres:17")], "from image")
        XCTAssertEqual(trace.relations[.network("default")], "on default")
        XCTAssertEqual(trace.relations[.dns], "db.container.local")

        // Degraded cluster + unknown-state container produce faults; stopped container does not.
        let degradedCluster = ClusterRecord(
            name: "dev", kubernetesVersion: "v1.32", cni: nil, sharedImageStore: true, removeWhenStopped: false,
            created: nil, labels: [:], state: .degraded,
            nodes: [
                .init(name: "dev", roles: ["control-plane"], state: "running", addresses: ["192.168.67.10"], ports: []),
                .init(name: "dev-worker-1", roles: ["worker"], state: "stopped", addresses: [], ports: [])
            ]
        )
        let faults = SwitchboardFault.detect(
            engineRunning: true, engineInstalled: true, engineStopReason: nil, unsupportedVersion: nil,
            containers: [pg, stoppedCtr, unknownCtr], clusters: [degradedCluster], containerError: nil, imageError: nil
        )
        XCTAssertEqual(faults.count, 2)
        XCTAssertEqual(faults[0].name, "worker")
        XCTAssertEqual(faults[0].reason, "state unknown")
        XCTAssertEqual(faults[0].primaryAction, .focusLogs(.container("worker")))
        XCTAssertEqual(faults[0].secondaryAction, .focusInspect(.container("worker")))
        XCTAssertEqual(faults[1].name, "dev-worker-1")
    }
    func testSwitchboardContainerFaultRule() {
        // Apple Container 1.7.1 RuntimeStatus is only unknown, stopped, running, or stopping.
        XCTAssertTrue(SwitchboardFault.isFaultedState("unknown"))
        XCTAssertTrue(SwitchboardFault.isFaultedState(" UNKNOWN "))
        XCTAssertFalse(SwitchboardFault.isFaultedState("running"))
        XCTAssertFalse(SwitchboardFault.isFaultedState("stopped"))
        XCTAssertFalse(SwitchboardFault.isFaultedState("stopping"))
        // Legacy/non-1.7.1 heuristic strings must not fire.
        for nonFault in ["crashed (137)", "failed", "error", "dead", "unhealthy", "restarting", "exited"] {
            XCTAssertFalse(SwitchboardFault.isFaultedState(nonFault))
        }

        let rows = [
            ContainerRow(id: "c1", name: "c1", image: "alpine", state: "running", status: "", ports: ""),
            ContainerRow(id: "c2", name: "c2", image: "alpine", state: "stopped", status: "", ports: ""),
            ContainerRow(id: "c3", name: "c3", image: "alpine", state: "stopping", status: "", ports: ""),
            ContainerRow(id: "c4", name: "c4", image: "alpine", state: "unknown", status: "", ports: "")
        ]
        let faults = SwitchboardFault.detect(
            engineRunning: true, engineInstalled: true, engineStopReason: nil, unsupportedVersion: nil,
            containers: rows, clusters: [], containerError: nil, imageError: nil
        )
        XCTAssertEqual(faults.count, 1)
        XCTAssertEqual(faults[0].name, "c4")
        XCTAssertEqual(faults[0].reason, "state unknown")
        XCTAssertEqual(faults[0].primaryLabel, "Logs")
        XCTAssertEqual(faults[0].primaryAction, .focusLogs(.container("c4")))
        XCTAssertEqual(faults[0].secondaryLabel, "Inspect")
        XCTAssertEqual(faults[0].secondaryAction, .focusInspect(.container("c4")))

        // A failing compose healthcheck is an issue only while the container runs.
        XCTAssertEqual(SwitchboardFault.containerIssueText(state: "running", running: true, unhealthy: true), "unhealthy")
        XCTAssertNil(SwitchboardFault.containerIssueText(state: "stopped", running: false, unhealthy: true))
        XCTAssertNil(SwitchboardFault.containerIssueText(state: "running", running: true, unhealthy: false))
        XCTAssertEqual(SwitchboardFault.containerIssueText(state: "unknown", running: false, unhealthy: true), "state unknown")
        let withHealth = SwitchboardFault.detect(
            engineRunning: true, engineInstalled: true, engineStopReason: nil, unsupportedVersion: nil,
            containers: rows, clusters: [], containerError: nil, imageError: nil, unhealthyContainerIDs: ["c1", "c2"]
        )
        XCTAssertEqual(withHealth.map(\.name), ["c1", "c4"])
        XCTAssertEqual(withHealth[0].reason, "unhealthy")
        XCTAssertEqual(withHealth[0].primaryAction, .focusLogs(.container("c1")))
    }
    func testSwitchboardCommandParserAndNodeGuard() throws {
        let web = ContainerRow(id: "web-api", name: "web-api", image: "web:dev", state: "running", status: "", ports: "")
        let cluster = ClusterRecord(
            name: "dev", kubernetesVersion: "v1.32", cni: nil, sharedImageStore: false, removeWhenStopped: false,
            created: nil, labels: [:], state: .running,
            nodes: [
                .init(name: "dev", roles: ["control-plane"], state: "running", addresses: [], ports: []),
                .init(name: "dev-worker-1", roles: ["worker"], state: "running", addresses: [], ports: [])
            ]
        )
        let ctx = SwitchboardCommandParser.Context(containers: [web], clusters: [cluster], machines: [MachineRecord(name: "arm-ci", state: "running")])

        let runMapped = try XCTUnwrap(SwitchboardCommandParser.parse("run nginx on 8089:80", context: ctx))
        XCTAssertEqual(runMapped.cliPreview, "container run --detach --name nginx-8089 --network default --publish 8089:80 nginx")
        XCTAssertEqual(runMapped.action, .runContainer(arguments: ["run", "--detach", "--name", "nginx-8089", "--network", "default", "--publish", "8089:80", "nginx"], image: "nginx", name: "nginx-8089"))

        let logsParsed = try XCTUnwrap(SwitchboardCommandParser.parse("logs web-api", context: ctx))
        XCTAssertEqual(logsParsed.action, .openLogs(.container("web-api")))

        let shellParsed = try XCTUnwrap(SwitchboardCommandParser.parse("shell web-api", context: ctx))
        XCTAssertEqual(shellParsed.action, .openShell(.container("web-api")))

        let pullParsed = try XCTUnwrap(SwitchboardCommandParser.parse("pull alpine", context: ctx))
        XCTAssertEqual(pullParsed.action, .pullImage(reference: "alpine:latest"))

        let dfParsed = try XCTUnwrap(SwitchboardCommandParser.parse("df", context: ctx))
        XCTAssertEqual(dfParsed.action, .openDisk)

        let kcParsed = try XCTUnwrap(SwitchboardCommandParser.parse("kubeconfig", context: ctx))
        XCTAssertEqual(kcParsed.action, .writeKubeconfig(cluster: "dev"))

        // Lifecycle commands on cluster nodes MUST be refused in 1.7.1.
        for phrase in ["stop dev-worker-1", "start dev-worker-1", "restart dev-worker-1", "container delete dev-worker-1"] {
            let blocked = try XCTUnwrap(SwitchboardCommandParser.parse(phrase, context: ctx))
            XCTAssertTrue(blocked.isWarning)
            if case .blockedClusterNodeLifecycle(let clu, let nd, _) = blocked.action {
                XCTAssertEqual(clu, "dev"); XCTAssertEqual(nd, "dev-worker-1")
            } else {
                XCTFail("Expected blocked cluster node lifecycle for: \(phrase)")
            }
        }

        // Raw CLI commands only refuse exact node names; a container whose name is part of a node name is not blocked.
        let rawStop = try XCTUnwrap(SwitchboardCommandParser.parse("container stop dev", context: SwitchboardCommandParser.Context(containers: [web], clusters: [cluster])))
        XCTAssertTrue(rawStop.isWarning)
        let looseCtx = SwitchboardCommandParser.Context(
            containers: [ContainerRow(id: "worker", name: "worker", image: "web:dev", state: "running", status: "", ports: "")],
            clusters: [cluster]
        )
        let stopWorker = try XCTUnwrap(SwitchboardCommandParser.parse("stop worker", context: looseCtx))
        XCTAssertEqual(stopWorker.action, .stopContainer(id: "worker"))
        let rawStopWorker = try XCTUnwrap(SwitchboardCommandParser.parse("container stop worker", context: looseCtx))
        XCTAssertEqual(rawStopWorker.action, .stopContainer(id: "worker"))

        // Literal quoting preserved with no shell evaluation.
        let rawRun = try XCTUnwrap(SwitchboardCommandParser.parse("run --env 'TOKEN=$(rm -rf /)' alpine", context: ctx))
        XCTAssertTrue(rawRun.cliPreview.contains("'TOKEN=$(rm -rf /)'"))
    }
    func testSwitchboardDestructiveAndInteractiveCLI() throws {
        let web = ContainerRow(id: "web", name: "web", image: "nginx", state: "running", status: "", ports: "")
        let ctx = SwitchboardCommandParser.Context(containers: [web])

        // Destructive raw `container …` commands must require confirmation and preserve the exact command.
        let destructiveCases = [
            "container delete web",
            "container rm web",
            "container delete --all",
            "container delete -a",
            "container prune",
            "container prune --all",
            "container image prune -a",
            "container system stop",
            "container kill web",
            "container stop --all",
            "container stop -a",
            "container registry logout ghcr.io",
            "container volume delete pgdata",
            "container network delete backend",
            "container image delete alpine",
            "container cluster delete dev",
            "container machine delete ubuntu",
            "container builder delete --force"
        ]
        for cmd in destructiveCases {
            let parsed = try XCTUnwrap(SwitchboardCommandParser.parse(cmd, context: ctx))
            XCTAssertTrue(parsed.requiresConfirmation)
            XCTAssertTrue(parsed.isWarning)
            XCTAssertEqual(parsed.cliPreview, cmd)
            if case .rawCLI = parsed.action { } else { XCTFail("Expected rawCLI for destructive command: \(cmd)") }
        }

        // Non-destructive commands must not trigger destructive confirmation.
        XCTAssertFalse(SwitchboardCommandParser.isDestructiveCLI(["list", "--all"]))
        XCTAssertFalse(SwitchboardCommandParser.isDestructiveCLI(["stop", "web"]))
        XCTAssertFalse(SwitchboardCommandParser.isDestructiveCLI(["stop", "-t", "10", "web"]))
        XCTAssertFalse(SwitchboardCommandParser.isDestructiveCLI(["system", "status"]))
        XCTAssertFalse(SwitchboardCommandParser.isDestructiveCLI(["run", "-a", "arm64", "alpine"]))

        // Interactive flags and interactive exec must route to Terminal (never inline runner, never add --detach).
        let terminalCases = [
            "container run -i alpine /bin/sh",
            "container run -t alpine /bin/sh",
            "container run -it alpine /bin/sh",
            "container run --interactive --tty alpine /bin/sh",
            "container exec -it web /bin/bash",
            "container exec -i web cat",
            "container exec -t web top",
            "container exec --interactive web sh",
            "container exec --tty web top",
            "container exec web /bin/sh",
            "container exec web",
            "container registry login ghcr.io",
            "container machine run --name ubuntu"
        ]
        for cmd in terminalCases {
            let parsed = try XCTUnwrap(SwitchboardCommandParser.parse(cmd, context: ctx))
            XCTAssertTrue(parsed.runsInTerminal)
            XCTAssertEqual(parsed.cliPreview, cmd)
            XCTAssertFalse(parsed.cliPreview.contains("--detach"))
        }

        // Non-interactive exec and commands where `-i`/`-t` mean input/tag/time must NOT trigger Terminal routing.
        XCTAssertFalse(SwitchboardCommandParser.requiresTerminalCLI(["exec", "web", "ls", "-la"]))
        XCTAssertFalse(SwitchboardCommandParser.requiresTerminalCLI(["exec", "web", "ls", "-t"]))
        XCTAssertFalse(SwitchboardCommandParser.requiresTerminalCLI(["image", "load", "-i", "/tmp/a.tar"]))
        XCTAssertFalse(SwitchboardCommandParser.requiresTerminalCLI(["build", "-t", "app:dev", "/tmp/ctx"]))
        XCTAssertFalse(SwitchboardCommandParser.requiresTerminalCLI(["stop", "-t", "10", "web"]))
        let inlineExec = try XCTUnwrap(SwitchboardCommandParser.parse("container exec web ls -la", context: ctx))
        XCTAssertFalse(inlineExec.runsInTerminal)
        XCTAssertEqual(inlineExec.action, .rawCLI(arguments: ["exec", "web", "ls", "-la"]))
    }
    func testSwitchboardRunPortsAndEmptyKubeconfig() throws {
        let emptyCtx = SwitchboardCommandParser.Context()

        // Pure port token parser.
        XCTAssertEqual(SwitchboardCommandParser.parseRunPort("8080"), .hostOnly(host: "8080"))
        XCTAssertEqual(SwitchboardCommandParser.parseRunPort("8080:80"), .mapping(host: "8080", container: "80"))
        XCTAssertNil(SwitchboardCommandParser.parseRunPort("0"))
        XCTAssertNil(SwitchboardCommandParser.parseRunPort("70000"))
        XCTAssertNil(SwitchboardCommandParser.parseRunPort("8080:"))
        XCTAssertNil(SwitchboardCommandParser.parseRunPort("abc"))

        // Explicit H:C runs directly with --publish H:C.
        let mapped = try XCTUnwrap(SwitchboardCommandParser.parse("run nginx on 8080:80", context: emptyCtx))
        XCTAssertEqual(mapped.action, .runContainer(
            arguments: ["run", "--detach", "--name", "nginx-8080", "--network", "default", "--publish", "8080:80", "nginx"],
            image: "nginx",
            name: "nginx-8080"
        ))
        XCTAssertEqual(mapped.cliPreview, "container run --detach --name nginx-8080 --network default --publish 8080:80 nginx")

        // Single host port opens the Run form prefilled with host port instead of guessing :80.
        let single = try XCTUnwrap(SwitchboardCommandParser.parse("run nginx on 8080", context: emptyCtx))
        XCTAssertEqual(single.action, .openRunForm(image: "nginx", name: "nginx-8080", hostPort: "8080"))
        XCTAssertFalse(single.cliPreview.contains("8080:80"))

        // `kubeconfig` with no clusters shows "No clusters" instead of fabricating a name.
        let noClu = try XCTUnwrap(SwitchboardCommandParser.parse("kubeconfig", context: emptyCtx))
        XCTAssertEqual(noClu.title, "No clusters")
        XCTAssertTrue(noClu.isWarning)
        XCTAssertEqual(noClu.action, .noClusters)
    }
    func testSwitchboardReviewEdgeCases() throws {
        let web = ContainerRow(id: "web", name: "web", image: "nginx", state: "running", status: "", ports: "")
        let cluster = ClusterRecord(
            name: "cluster-dev", kubernetesVersion: "v1.35.5", state: .degraded,
            nodes: [
                .init(name: "cluster-dev", roles: ["control-plane"], state: "running"),
                .init(name: "cluster-dev-worker-1", roles: ["worker"], state: "running"),
                .init(name: "cluster-dev-worker-2", roles: ["worker"], state: "stopped")
            ]
        )
        let ctx = SwitchboardCommandParser.Context(containers: [web], clusters: [cluster])

        // Boolean flags `--ssh` and `--virtualization` on `container run` must not swallow `-it`.
        XCTAssertTrue(SwitchboardCommandParser.requiresTerminalCLI(["run", "--ssh", "-it", "alpine", "/bin/sh"]))
        XCTAssertTrue(SwitchboardCommandParser.requiresTerminalCLI(["run", "--virtualization", "-it", "alpine", "/bin/sh"]))
        XCTAssertFalse(SwitchboardCommandParser.requiresTerminalCLI(["run", "--shm-size", "64m", "alpine"]))

        // `--` terminates option parsing without breaking `exec` positional scanning.
        XCTAssertFalse(SwitchboardCommandParser.requiresTerminalCLI(["exec", "web", "--", "ls", "-la"]))
        XCTAssertTrue(SwitchboardCommandParser.requiresTerminalCLI(["exec", "--", "web", "/bin/sh"]))
        XCTAssertTrue(SwitchboardCommandParser.requiresTerminalCLI(["exec", "web", "--", "/bin/sh"]))

        // `container clean <id>` is a real 1.7.1 command and must not be hijacked to `.openDisk`; bare `clean` opens Disk.
        let rawClean = try XCTUnwrap(SwitchboardCommandParser.parse("container clean web", context: ctx))
        XCTAssertEqual(rawClean.action, .rawCLI(arguments: ["clean", "web"]))
        let bareClean = try XCTUnwrap(SwitchboardCommandParser.parse("clean", context: ctx))
        XCTAssertEqual(bareClean.action, .openDisk)

        // Build commands (container or docker spelling) go through the build translator; absolute paths build directly
        // once they check out, relative ones open the Build panel with the project folder.
        let rawBuild = try XCTUnwrap(SwitchboardCommandParser.parse("container build --no-cache -t local/app:dev /tmp", context: ctx))
        var rawOptions = BuildOptions(context: "/tmp"); rawOptions.tags = ["local/app:dev"]; rawOptions.noCache = true
        XCTAssertEqual(rawBuild.action, .build(rawOptions))
        XCTAssertEqual(rawBuild.cliPreview, "container build --progress plain --tag local/app:dev --no-cache /tmp")
        let dockerBuild = try XCTUnwrap(SwitchboardCommandParser.parse("docker build -t api:dev .", context: .init(buildFolder: "/p/api")))
        XCTAssertEqual(dockerBuild.action, .openBuild(folder: "/p/api", command: "docker build -t api:dev ."))
        let badBuild = try XCTUnwrap(SwitchboardCommandParser.parse("docker build -t api:dev", context: ctx))
        XCTAssertTrue(badBuild.isWarning)
        var remembered = BuildOptions(context: "/p/api"); remembered.tags = ["api:dev"]; remembered.push = true
        let rebuild = try XCTUnwrap(SwitchboardCommandParser.parse("rebuild api", context: .init(recentBuilds: [RecentBuild(options: remembered)])))
        XCTAssertEqual(rebuild.action, .build(remembered))
        XCTAssertEqual(rebuild.cliPreview, "container build --progress plain --tag api:dev /p/api && container image push --progress plain api:dev")
        XCTAssertTrue(try XCTUnwrap(SwitchboardCommandParser.parse("rebuild", context: ctx)).isWarning)
        let rawWriteConfig = try XCTUnwrap(SwitchboardCommandParser.parse("container cluster write-config --name cluster-dev --kubeconfig /tmp/kc", context: ctx))
        XCTAssertEqual(rawWriteConfig.action, .rawCLI(arguments: ["cluster", "write-config", "--name", "cluster-dev", "--kubeconfig", "/tmp/kc"]))

        // Registry ports do not corrupt the generated container name in `run <image>`.
        let regPortRun = try XCTUnwrap(SwitchboardCommandParser.parse("run localhost:5000/my-app:v1 on 8080:80", context: ctx))
        XCTAssertEqual(regPortRun.action, .runContainer(
            arguments: ["run", "--detach", "--name", "my-app-8080", "--network", "default", "--publish", "8080:80", "localhost:5000/my-app:v1"],
            image: "localhost:5000/my-app:v1",
            name: "my-app-8080"
        ))

        // `ClusterNodeSpecs.parse` ignores dash placeholders and `shortNodeName` keeps control plane named after the cluster.
        let dashNodes = "CLUSTER  NODE          ROLE    STATE    CPUS  MEMORY  ADDR  PORTS\ndev      dev-worker-1  worker  stopped  -     -\n"
        XCTAssertEqual(ClusterNodeSpecs.parse(dashNodes), [:])
        XCTAssertEqual(ClusterRecord.shortNodeName("cluster-dev", in: "cluster-dev"), "cluster-dev")
        XCTAssertEqual(ClusterRecord.shortNodeName("cluster-dev-worker-1", in: "cluster-dev"), "worker-1")
    }
    func testSwitchboardOfflineResetPollTiersAndDropdownSelection() throws {
        // 1) Named volume metadata: driver/format from 1.8.0, usedLabel falls back to "—" (never capacity or driver).
        let localVol = VolumeRecord(name: "pgdata", driver: "local", format: "ext4")
        XCTAssertEqual(localVol.usedLabel, "—")
        XCTAssertEqual(VolumeRecord(name: "custom", driver: "nfs", capacityBytes: 549_755_813_888).usedLabel, "—")
        XCTAssertEqual(VolumeRecord.sectionHeader(for: [localVol]), "VOLUMES · LOCAL")
        XCTAssertEqual(VolumeRecord.sectionHeader(for: [localVol, VolumeRecord(name: "other", driver: "nfs")]), "VOLUMES")
        XCTAssertEqual(VolumeRecord.sectionHeader(for: []), "VOLUMES")
        let parsedVol = try XCTUnwrap(try VolumeRecord.parseJSON(#"[{"id":"pgdata","configuration":{"name":"pgdata","driver":"local","format":"ext4","source":"/vols/pgdata/volume.img"}}]"#).first)
        XCTAssertEqual(parsedVol.driver, "local")
        XCTAssertEqual(parsedVol.format, "ext4")
        XCTAssertEqual(parsedVol.usedLabel, "—")

        // 2) Engine-stopped / CLI-missing offline reset clears all daemon-owned running state.
        let offline = SwitchboardDaemonState.offlineReset()
        XCTAssertTrue(offline.containers.isEmpty && offline.images.isEmpty && offline.networks.isEmpty && offline.volumes.isEmpty)
        XCTAssertTrue(offline.clusters.isEmpty && offline.clusterNodeSpecs.isEmpty && offline.machines.isEmpty)
        XCTAssertNil(offline.builderStatus)
        XCTAssertNil(offline.systemStatus)

        // 3) 30 s background menu-bar poll reads ONLY the container list; active fast/full tiers exclude stats.
        XCTAssertEqual(SwitchboardPollTier.backgroundMenuBar.commandPaths, [["list", "--all", "--format", "json"]])
        XCTAssertFalse(SwitchboardPollTier.backgroundMenuBar.readsAuxiliaryResources)
        XCTAssertTrue(SwitchboardPollTier.activeFast.readsAuxiliaryResources)
        XCTAssertTrue(SwitchboardPollTier.activeFast.commandPaths.contains(["image", "list", "--format", "json"]))
        XCTAssertFalse(SwitchboardPollTier.activeFast.commandPaths.contains(["stats", "--format", "json", "--no-stream"]))
        XCTAssertTrue(SwitchboardPollTier.activeFull.commandPaths.contains(["system", "df", "--format", "json"]))
        XCTAssertTrue(SwitchboardPollTier.activeFull.commandPaths.contains(["cluster", "list", "--nodes"]))

        // 4) ⌘K dropdown selection wraps cleanly in both directions and clamps on count shrink.
        XCTAssertNil(SwitchboardDropdownSelection.move(current: nil, step: .down, count: 0))
        XCTAssertNil(SwitchboardDropdownSelection.move(current: 0, step: .up, count: 0))
        XCTAssertEqual(SwitchboardDropdownSelection.move(current: nil, step: .down, count: 3), 0)
        XCTAssertEqual(SwitchboardDropdownSelection.move(current: 0, step: .down, count: 3), 1)
        XCTAssertEqual(SwitchboardDropdownSelection.move(current: 2, step: .down, count: 3), 0)
        XCTAssertEqual(SwitchboardDropdownSelection.move(current: nil, step: .up, count: 3), 2)
        XCTAssertEqual(SwitchboardDropdownSelection.move(current: 0, step: .up, count: 3), 2)
        XCTAssertEqual(SwitchboardDropdownSelection.move(current: 2, step: .up, count: 3), 1)
        XCTAssertEqual(SwitchboardDropdownSelection.move(current: 99, step: .down, count: 3), 0)
        XCTAssertEqual(SwitchboardDropdownSelection.clamp(5, count: 3), 2)
        XCTAssertEqual(SwitchboardDropdownSelection.clamp(1, count: 3), 1)
        XCTAssertNil(SwitchboardDropdownSelection.clamp(1, count: 0))
        XCTAssertNil(SwitchboardDropdownSelection.clamp(nil, count: 3))
    }
    func testSwitchboardFollowUpHelpers() throws {
        // 1) VM metadata matches container/node "N CPU · mem" format.
        let runningVM = MachineRecord(name: "ubuntu-dev", state: "running", ip: "192.168.67.5", cpus: "4", memory: "4 GB")
        XCTAssertEqual(runningVM.metaSummary, "4 CPU · 4 GB · .5")
        let stoppedVM = MachineRecord(name: "fedora-arm", state: "stopped", ip: "", cpus: "2", memory: "2 GB")
        XCTAssertEqual(stoppedVM.metaSummary, "2 CPU · 2 GB · stopped")
        let suffixedVM = MachineRecord(name: "legacy", state: "stopped", cpus: "4c", memory: "8 GB")
        XCTAssertEqual(suffixedVM.metaSummary, "4 CPU · 8 GB · stopped")

        // 2) Deck tab availability per resource kind (no Files on 1.7.1 cluster nodes; no unusable tabs on volumes/images/networks/engine/VMs).
        XCTAssertEqual(SwitchboardResourceID.container("web").supportedDeckTabs, [.logsExec, .overview, .stats, .files, .inspect])
        XCTAssertEqual(SwitchboardResourceID.clusterNode(cluster: "dev", node: "dev-worker-1").supportedDeckTabs, [.logsExec, .overview, .stats, .inspect])
        XCTAssertFalse(SwitchboardResourceID.clusterNode(cluster: "dev", node: "dev-worker-1").supportedDeckTabs.contains(.files))
        XCTAssertEqual(SwitchboardResourceID.cluster("dev").supportedDeckTabs, [.logsExec, .overview, .inspect])
        XCTAssertEqual(SwitchboardResourceID.machine("ubuntu").supportedDeckTabs, [.logsExec, .overview, .inspect])
        XCTAssertEqual(SwitchboardResourceID.engine.supportedDeckTabs, [.logsExec, .overview, .inspect])
        XCTAssertEqual(SwitchboardResourceID.builder.supportedDeckTabs, [.logsExec, .overview, .inspect])
        for storageOrNet in [SwitchboardResourceID.volume("pgdata"), .image("postgres:17"), .unusedImages, .network("default"), .dns, .registry("ghcr.io")] {
            XCTAssertEqual(storageOrNet.supportedDeckTabs, [.overview, .inspect])
        }

        // 3) Relation-first readable segments for Overview and Trace chips (never backwards or doubled).
        func joined(_ link: SwitchboardTrace.Link) -> String {
            let parts = link.readableParts
            return [parts.prefix, parts.target, parts.suffix].filter { !$0.isEmpty }.joined(separator: " ")
        }
        XCTAssertEqual(joined(SwitchboardTrace.Link(id: .container("postgres"), name: "postgres", relation: "mounted by")), "mounted by postgres")
        XCTAssertEqual(joined(SwitchboardTrace.Link(id: .network("default"), name: "default", relation: "on default")), "network default")
        XCTAssertEqual(joined(SwitchboardTrace.Link(id: .dns, name: "container.local", relation: "api.container.local")), "alias api.container.local")
        XCTAssertEqual(joined(SwitchboardTrace.Link(id: .image("web-api:dev"), name: "web-api:dev", relation: "from image")), "image web-api:dev")
        XCTAssertEqual(joined(SwitchboardTrace.Link(id: .container("caddy-proxy"), name: "caddy-proxy", relation: "shares app-config")), "shares app-config with caddy-proxy")
        XCTAssertEqual(joined(SwitchboardTrace.Link(id: .container("postgres"), name: "postgres", relation: "uses postgres (DATABASE_URL)")), "uses postgres (DATABASE_URL)")
        XCTAssertEqual(joined(SwitchboardTrace.Link(id: .container("web-api"), name: "web-api", relation: "used by web-api")), "used by web-api")
        XCTAssertEqual(joined(SwitchboardTrace.Link(id: .engine, name: "engine", relation: "engine")), "engine")

        // 4) Exec availability & context-accurate unavailable messages.
        let engineExec = SwitchboardExecStatus.evaluate(target: .engine, engineRunning: true)
        XCTAssertFalse(engineExec.available)
        XCTAssertTrue(engineExec.unavailableMessage.lowercased().contains("not available for the engine"))
        XCTAssertFalse(engineExec.unavailableMessage.lowercased().contains("start this resource"))
        let runningNodeExec = SwitchboardExecStatus.evaluate(target: .clusterNode(cluster: "dev", node: "dev-worker-1"), engineRunning: true, nodeRunning: true)
        XCTAssertTrue(runningNodeExec.available)
        let stoppedNodeExec = SwitchboardExecStatus.evaluate(target: .clusterNode(cluster: "dev", node: "dev-worker-2"), engineRunning: true, nodeRunning: false)
        XCTAssertFalse(stoppedNodeExec.available)
        XCTAssertTrue(stoppedNodeExec.unavailableMessage.contains("dev"))
        XCTAssertFalse(stoppedNodeExec.unavailableMessage.lowercased().contains("start this resource"))
        let stoppedCtrExec = SwitchboardExecStatus.evaluate(target: .container("db-migrate"), engineRunning: true, containerRunning: false)
        XCTAssertFalse(stoppedCtrExec.available)
        XCTAssertTrue(stoppedCtrExec.unavailableMessage.lowercased().contains("start this container"))
        let stoppedEngineExec = SwitchboardExecStatus.evaluate(target: .container("web"), engineRunning: false, containerRunning: true)
        XCTAssertFalse(stoppedEngineExec.available)

        // 5) Engine-stopped fault offers Details only (single primary Start engine stays in setup card).
        let stoppedFaults = SwitchboardFault.detect(
            engineRunning: false, engineInstalled: true, engineStopReason: nil, unsupportedVersion: nil,
            containers: [], clusters: [], containerError: nil, imageError: nil
        )
        XCTAssertEqual(stoppedFaults.count, 1)
        XCTAssertEqual(stoppedFaults[0].primaryLabel, "Details")
        XCTAssertEqual(stoppedFaults[0].primaryAction, .openEngineModal)
        XCTAssertNil(stoppedFaults[0].secondaryLabel)

        // 6) Run draft preview tokens match executed argv exactly and include all populated fields without fabricating empty ones.
        let emptyDraft = SwitchboardRunDraft()
        XCTAssertNotNil(emptyDraft.problem)
        XCTAssertEqual(emptyDraft.previewTokens().last, "<image>")
        XCTAssertFalse(emptyDraft.previewTokens().contains("nginx:alpine"))

        let fullDraft = SwitchboardRunDraft(
            image: "nginx:alpine",
            name: "edge-proxy",
            hostPort: "8080",
            containerPort: "80",
            network: "backend",
            volume: "app-config:/etc/app:ro",
            cpus: "2",
            memory: "512m",
            env: "NODE_ENV=development, LOG_LEVEL=debug"
        )
        XCTAssertNil(fullDraft.problem)
        let exactArgs = try fullDraft.runArguments()
        XCTAssertEqual(fullDraft.previewTokens(), ["container"] + exactArgs.map(Command.quote))
        XCTAssertTrue(exactArgs.contains("--name") && exactArgs.contains("edge-proxy"))
        XCTAssertTrue(exactArgs.contains("--publish") && exactArgs.contains("8080:80"))
        XCTAssertTrue(exactArgs.contains("--volume") && exactArgs.contains("app-config:/etc/app:ro"))
        XCTAssertTrue(exactArgs.contains("--env") && exactArgs.contains("NODE_ENV=development") && exactArgs.contains("LOG_LEVEL=debug"))
        XCTAssertTrue(exactArgs.contains("--network") && exactArgs.contains("backend"))
        XCTAssertTrue(exactArgs.contains("--cpus") && exactArgs.contains("2"))
        XCTAssertTrue(exactArgs.contains("--memory") && exactArgs.contains("512m"))

        // A comma inside a value stays in it; only a comma before another `KEY=` or a line break starts an entry.
        XCTAssertEqual(SwitchboardRunDraft.environmentEntries("HOSTS=a,b, LOG_LEVEL=debug"), ["HOSTS=a,b", "LOG_LEVEL=debug"])
        XCTAssertEqual(SwitchboardRunDraft.environmentEntries("A=1,B=2,\nC=x,y"), ["A=1", "B=2", "C=x,y"])
        XCTAssertEqual(SwitchboardRunDraft.environmentEntries(" , "), [])

        // Published ranges, as `--publish` accepts them: both sides equally long, ports from 1 to 65535.
        for good in ["8080:80", "127.0.0.1:8080:80/udp", "8000-8002:9000-9002", "[::1]:8000-8001:80-81/tcp"] {
            XCTAssertTrue(RunOptions.isPortMapping(good))
        }
        for bad in ["8080", "8000-8002:9000-9001", "8002-8000:80-82", "0:80", "70000:80", "8080:80/sctp", "8000-:80"] {
            XCTAssertFalse(RunOptions.isPortMapping(bad))
        }
        var range = RunOptions(image: "nginx"); range.ports = ["8000-8002:9000-9002"]
        XCTAssertTrue(try range.arguments().contains("8000-8002:9000-9002"))

        // Build draft keeps placeholders atomic (no unrequested quotes).
        let emptyBuild = SwitchboardBuildDraft()
        XCTAssertEqual(emptyBuild.previewTokens(), ["container", "build", "--progress", "plain", "<context-dir>"])

        // Command token splitter keeps flags and quoted strings intact.
        let splitTokens = SwitchboardCommandTokens.split("container run --publish 8080:80 --env 'TOKEN=$(rm -rf /)' nginx")
        XCTAssertEqual(splitTokens, ["container", "run", "--publish", "8080:80", "--env", "'TOKEN=$(rm -rf /)'", "nginx"])

        // 7) Trace bar layout fits chips without clipping and reserves room for "+N more".
        XCTAssertEqual(SwitchboardTraceBarLayout.visibleCount(itemWidths: [80, 90, 70], availableWidth: 300), 3)
        XCTAssertEqual(SwitchboardTraceBarLayout.visibleCount(itemWidths: [80, 90, 70, 110], availableWidth: 260, moreChipWidth: 66, spacing: 5), 2)
        XCTAssertEqual(SwitchboardTraceBarLayout.visibleCount(itemWidths: [200, 200], availableWidth: 100, moreChipWidth: 66, spacing: 5), 0)
    }

    func testMenuBarListGroupsAndFolds() {
        func row(_ name: String, _ state: String = "running", stack: String? = nil, service: String? = nil) -> ContainerRow {
            var details = ContainerDetails()
            if let stack { details.labels = [ComposeLabels.project: stack, ComposeLabels.service: service ?? name] }
            return ContainerRow(id: name, name: name, image: "", state: state, status: "", ports: "", details: details)
        }
        let few = MenuBarList(containers: [
            row("web10"), row("web2"), row("old", "stopped"), row("broken", "unknown"),
            row("shop-web", stack: "shop", service: "web"), row("shop-job", "stopped", stack: "shop", service: "job"),
            row("shop-api", stack: "shop", service: "api"),
            row("solo-app", stack: "solo", service: "app"),
            row("off-a", "stopped", stack: "off", service: "a"), row("off-b", "stopped", stack: "off", service: "b")
        ], issues: ["broken"])
        // Issues first, then running containers in natural order, then stacks; a one-container stack is a plain row.
        XCTAssertEqual(few.groups.map(\.id), ["container broken", "container solo-app", "container web2", "container web10", "stack shop"])
        guard case .stack(let shop)? = few.groups.last else { fatalError("no stack") }
        XCTAssertEqual(shop.rows.map(\.name), ["shop-api", "shop-web", "shop-job"])
        XCTAssertEqual(few.stopped.map(\.name), ["off-a", "off-b", "old"])
        XCTAssertEqual(few.rowCount, 8)
        XCTAssertFalse(few.isCompact)
        XCTAssertTrue(few.opensByDefault(shop))
        XCTAssertEqual(MenuBarList.title(of: shop.rows[0], inStack: true), "api")
        XCTAssertEqual(MenuBarList.title(of: shop.rows[0], inStack: false), "shop-api")

        // A long list: single-line rows, healthy stacks folded, the stack with an issue open and ahead of running ones.
        let many = MenuBarList(containers: (1...12).map { row("app\($0)") } + ["a", "b", "c"].flatMap { (stack: String) in
            ["one", "two"].map { (service: String) in row("\(stack)-\(service)", stack: stack, service: service) }
        }, issues: ["b-two"])
        XCTAssertEqual(many.rowCount, 21)
        XCTAssertTrue(many.isCompact)
        XCTAssertEqual(many.groups.first?.id, "stack b")
        let stacks = many.groups.compactMap { group -> MenuBarList.Stack? in if case .stack(let stack) = group { stack } else { nil } }
        XCTAssertEqual(stacks.map(\.name), ["b", "a", "c"])
        XCTAssertEqual(stacks[0].rows.map(\.name), ["b-two", "b-one"])
        XCTAssertEqual(stacks.map(many.opensByDefault), [true, false, false])
        // Restarted and healthy again: until the panel closes, the stack and the row stay where they were, without the issue.
        let fixed = MenuBarList(containers: [row("db"), row("late")] + (1...12).map { row("app\($0)") } + ["one", "two", "three"].map { (service: String) in
            row("b-\(service)", stack: "b", service: service)
        }, issues: [], recent: ["b-two", "late"])
        XCTAssertEqual(fixed.groups.prefix(2).map(\.id), ["container late", "stack b"])
        guard case .stack(let kept) = fixed.groups[1] else { fatalError("no stack") }
        XCTAssertTrue(fixed.opensByDefault(kept))
        XCTAssertFalse(kept.hasIssue)

        // The builder isn't one of the user's containers: one line when it runs, none when stopped, a normal row with an issue.
        func builder(_ state: String) -> ContainerRow {
            var details = ContainerDetails()
            details.labels = ["com.apple.container.resource.role": "builder"]
            return ContainerRow(id: "buildkit", name: "buildkit", image: "", state: state, status: "", ports: "", details: details)
        }
        XCTAssertTrue(builder("running").isBuilder)
        XCTAssertFalse(row("buildkit").isBuilder)
        let building = MenuBarList(containers: [row("web"), builder("running")], issues: [])
        XCTAssertEqual(building.builder?.id, "buildkit")
        XCTAssertEqual(building.groups.map(\.id), ["container web"])
        XCTAssertEqual(building.rowCount, 1)
        let idle = MenuBarList(containers: [row("web"), builder("stopped")], issues: [])
        XCTAssertNil(idle.builder)
        XCTAssertTrue(idle.stopped.isEmpty)
        let broken = MenuBarList(containers: [row("web"), builder("unknown")], issues: ["buildkit"])
        XCTAssertNil(broken.builder)
        XCTAssertEqual(broken.groups.map(\.id), ["container buildkit", "container web"])

        // Never past the screen's end, most of a large screen, nearly all of a small one.
        XCTAssertEqual(MenuBarList.panelHeight(visibleHeight: 1_400), 1_120)
        XCTAssertEqual(MenuBarList.panelHeight(visibleHeight: 700), 640)
        XCTAssertEqual(MenuBarList.panelHeight(visibleHeight: 600), 584)
    }

    func testTerminalTextAndLogChanges() {
        XCTAssertEqual(TerminalText.clean("plain\ttext\n"), "plain\ttext\n")
        XCTAssertEqual(TerminalText.clean("\u{1B}[1;31merror\u{1B}[0m: no\r\nnext\r\n"), "error: no\nnext\n")
        // A redrawn progress line keeps its last version, and a title sequence, charset switch or backspace leaves no trace.
        XCTAssertEqual(TerminalText.clean("start\n10%\r50%\r100%\ndone"), "start\n100%\ndone")
        XCTAssertEqual(TerminalText.clean("\u{1B}]0;title\u{07}a\u{1B}(Bb\u{1B}]8;;x\u{1B}\\c"), "abc")
        XCTAssertEqual(TerminalText.clean("né\u{08}o"), "no")
        XCTAssertEqual(TerminalText.clean("cut \u{1B}["), "cut ")
        XCTAssertEqual(TerminalText.clean("last\r"), "last\n")
        // Only text or an erase replaces a line after a carriage return, not a colour reset or a cursor switch.
        XCTAssertEqual(TerminalText.clean("done\r\u{1B}[0m\u{1B}[?25h\nnext\n"), "done\nnext\n")
        XCTAssertEqual(TerminalText.clean("50%\r\u{1B}[K\u{1B}[32m100%\u{1B}[0m\n"), "100%\n")
        XCTAssertEqual(TerminalText.clean("gone\r\u{1B}[2K\nnext\n"), "\nnext\n")

        let lines = (1...100).map { "line \($0)" }.joined(separator: "\n") + "\n"
        XCTAssertEqual(TerminalText.tail(lines, limit: 10_000, keep: 100), lines)
        let tail = TerminalText.tail(lines, limit: 200, keep: 100)
        XCTAssertTrue(tail.hasPrefix(TerminalText.droppedNote + "line ")); XCTAssertTrue(tail.hasSuffix("line 99\nline 100\n"))
        XCTAssertTrue(tail.utf8.count <= 100 + TerminalText.droppedNote.utf8.count)

        XCTAssertEqual(TextChange(from: "a\n", to: "a\n"), .none)
        XCTAssertEqual(TextChange(from: "é😀\n", to: "é😀\nb"), .append(from: 4))
        XCTAssertEqual(TextChange(from: "", to: "b"), .append(from: 0))
        XCTAssertEqual(TextChange(from: "a\nb\n", to: "b\nc\n"), .replace)
        XCTAssertEqual(TextChange(from: "abc", to: "ab"), .replace)
        XCTAssertEqual(TextChange(from: "é\n10%\n", to: "é\n20%\n"), .replaceEnd(from: 2))
        XCTAssertEqual(TextChange(from: "a\n10%", to: "a\nready\nb\n"), .replaceEnd(from: 2))
        XCTAssertEqual(TextChange(from: "a\nb\nc\n", to: "a\nc\n"), .replace)

        // A progress bar stays one line however its output is cut into chunks.
        func stream(_ chunks: [String]) -> String {
            var text = "", open = false
            for chunk in chunks { text = TerminalText.joined(text, TerminalText.Chunk(chunk), lineOpen: &open) }
            return text
        }
        XCTAssertEqual(stream(["start\n", "\r", "10%\r", "20%\r30%\r", "100%\n", "done\n"]), "start\n100%\ndone\n")
        XCTAssertEqual(stream(["10%\r", "\u{1B}[K\u{1B}[32m20%\u{1B}[0m\r", "\u{1B}[0m\n", "done"]), "20%\ndone")
        XCTAssertEqual(stream(["10%\r", "\nnext\n"]), "10%\nnext\n")
        XCTAssertEqual(stream(["10%\r", "\u{1B}[2K\nnext\n"]), "\nnext\n")
        XCTAssertEqual(stream(["a\r\n", "b\n", "c"]), "a\nb\nc")
        // The line being read is found again after older lines are dropped, unless it was dropped too.
        XCTAssertEqual(TextChange.offset(of: 4, in: "one\ntwo\nsix\n", movedTo: "two\nsix\nten\n", sample: 4), 0)
        XCTAssertNil(TextChange.offset(of: 0, in: "one\ntwo\n", movedTo: "two\nsix\n", sample: 4))
        XCTAssertNil(TextChange.offset(of: 99, in: "one", movedTo: "one"))

        XCTAssertEqual(TextSearch.lines(containing: "ERR", in: "ok\nerr 1\nok\nan err err\n"), "err 1\nan err err\n")
        XCTAssertEqual(TextSearch.lines(containing: "  ", in: "a\nb"), "a\nb")
        XCTAssertEqual(TextSearch.lines(containing: "z", in: "a\nb"), "")
        XCTAssertEqual(TextSearch.lastLine(of: "a\nb \n\n  \n"), "b "); XCTAssertEqual(TextSearch.lastLine(of: "one"), "one")
        XCTAssertNil(TextSearch.lastLine(of: "\n \n")); XCTAssertNil(TextSearch.lastLine(of: ""))
        XCTAssertEqual(["web", "web-1", "my-web", "db"].map { TextSearch.nameRank($0, query: "WEB") }, [0, 1, 2, 3])
    }

    func testRunnerResultLimitAndPolling() async throws {
        let store = Chunks()
        let result = try await Runner.run(Command("/bin/sh", ["-c", "i=0; while [ $i -lt 2000 ]; do echo line-$i; i=$((i+1)); done"]), timeout: 20,
                                          resultLimit: 10) { store.append($0) }
        XCTAssertEqual(result.output, "line-1999\n"); XCTAssertEqual(store.all.joined().split(separator: "\n").count, 2000)
        // A CRLF split between two reads arrives in one piece, so no line looks finished twice.
        let split = Chunks()
        _ = try await Runner.run(Command("/bin/sh", ["-c", "printf 'a\\r'; sleep 0.6; printf '\\nb\\n'"]), timeout: 10) { split.append($0) }
        XCTAssertEqual(split.all.map(TerminalText.clean).joined(), "a\nb\n")
        XCTAssertEqual(Runner.pollInterval(elapsed: 0, streaming: true), .milliseconds(5))
        XCTAssertEqual(Runner.pollInterval(elapsed: 1, streaming: false), .milliseconds(20))
        XCTAssertEqual(Runner.pollInterval(elapsed: 60, streaming: false), .milliseconds(50))
        XCTAssertEqual(Runner.pollInterval(elapsed: 60, streaming: true), .milliseconds(100))
        let started = Date()
        for _ in 0..<5 { _ = try await Runner.run(Command("/bin/sh", ["-c", ":"])) }
        XCTAssertTrue(Date().timeIntervalSince(started) < 2)
    }

    func testDockerBuildCommandLines() throws {
        // Half-typed in ⌘K, which parses on every key press.
        XCTAssertThrowsError(try BuildCommandLine.parse("docker build -o = .", folder: "/tmp"))
        XCTAssertThrowsError(try BuildCommandLine.parse("docker build -o type=local,= .", folder: "/tmp"))
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("arca-docker-\(UUID().uuidString)").path
        try fm.createDirectory(atPath: folder + "/docker", withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: folder) }
        _ = fm.createFile(atPath: folder + "/Dockerfile", contents: Data("FROM alpine\n".utf8))
        _ = fm.createFile(atPath: folder + "/docker/api.Dockerfile", contents: Data("FROM alpine\n".utf8))
        _ = fm.createFile(atPath: folder + "/npmrc", contents: Data("token\n".utf8))

        // The everyday line: relative context and Dockerfile resolve against the project folder.
        let line = try BuildCommandLine.parse("docker build -t api:dev -f docker/api.Dockerfile --build-arg VERSION=1.2 .", folder: folder)
        XCTAssertEqual(line.options.context, folder)
        XCTAssertEqual(line.options.dockerfile, folder + "/docker/api.Dockerfile")
        XCTAssertEqual(line.options.tags, ["api:dev"]); XCTAssertEqual(line.options.buildArgs, ["VERSION=1.2"])
        XCTAssertTrue(line.notes.isEmpty); XCTAssertNil(line.options.problem)
        XCTAssertEqual(try line.options.arguments(), ["build", "--progress", "plain", "--tag", "api:dev", "--file", folder + "/docker/api.Dockerfile",
                                                      "--build-arg", "VERSION=1.2", folder])

        // README-style multi-line buildx command: continuations, --opt=value, multi-platform, secrets, ssh, push.
        let readme = """
            DOCKER_BUILDKIT=1 docker buildx build \\
              --platform linux/amd64,linux/arm64 --tag=registry.example.com/team/api:1.0 \\
              --secret id=npm,src=npmrc --secret id=TOKEN --ssh default \\
              --label org.opencontainers.image.source=https://example.com --progress=tty \\
              --no-cache --pull --push --load --rm --network host --cache-from type=registry,ref=x ./
            """
        let rich = try BuildCommandLine.parse(readme, folder: folder)
        XCTAssertEqual(rich.options.platform, "linux/amd64,linux/arm64")
        XCTAssertEqual(rich.options.secrets, ["id=npm,src=" + folder + "/npmrc", "id=TOKEN"])
        XCTAssertTrue(rich.options.ssh && rich.options.noCache && rich.options.pull && rich.options.push)
        XCTAssertEqual(rich.options.progress, "plain")
        XCTAssertEqual(rich.options.labels, ["org.opencontainers.image.source=https://example.com"])
        XCTAssertEqual(rich.notes, ["container build has no --network, --cache-from; left out."])
        XCTAssertEqual(rich.options.pushArguments(), [["image", "push", "--progress", "plain", "registry.example.com/team/api:1.0"]])
        XCTAssertEqual(rich.options.terminalReason(environment: ["SSH_AUTH_SOCK": "/tmp/agent"]), "Secret TOKEN comes from your shell environment, which Arca can't see.")
        XCTAssertNil(rich.options.terminalReason(environment: ["SSH_AUTH_SOCK": "/tmp/agent", "TOKEN": "x"]))
        var twoSecrets = rich.options; twoSecrets.secrets.append("id=npm2,env=NPM_TOKEN")
        XCTAssertNotNil(twoSecrets.terminalReason(environment: ["SSH_AUTH_SOCK": "/tmp/agent", "TOKEN": "x"]))
        XCTAssertNil(BuildOptions(context: folder).terminalReason(environment: [:]))
        var sshOnly = BuildOptions(context: folder); sshOnly.ssh = true
        XCTAssertNotNil(sshOnly.terminalReason(environment: [:]))
        let rendered = BuildCommandLine.render(rich.options, folder: folder)
        XCTAssertTrue(rendered.hasPrefix("container build --tag registry.example.com/team/api:1.0 "))
        XCTAssertTrue(rendered.hasSuffix(" --no-cache --pull --push ."))
        XCTAssertEqual(try BuildCommandLine.parse(rendered, folder: folder).options, rich.options)

        // A bare id=NAME reads the variable NAME, or the file NAME in the folder when no such variable is set (BuildKit's fallback).
        XCTAssertEqual(try BuildCommandLine.parse("docker build --secret id=npmrc -t a .", folder: folder).options.secrets, ["id=npmrc,src=" + folder + "/npmrc"])
        XCTAssertEqual(try BuildCommandLine.parse(arguments: ["docker", "build", "--secret", "id=npmrc", "-t", "a", "."], folder: folder,
                                                  environment: ["npmrc": "x"]).options.secrets, ["id=npmrc"])
        XCTAssertEqual(try BuildCommandLine.parse("docker build --secret type=env,id=npmrc -t a .", folder: folder).options.secrets, ["id=npmrc"])

        // Short flags glued to values, docker's secret spellings, outputs, and container-only sizes.
        let glued = try BuildCommandLine.parse("podman build -tapp:1 -q --secret type=file,source=npmrc --secret env=GH_TOKEN -o out .", folder: folder)
        XCTAssertEqual(glued.options.tags, ["app:1"]); XCTAssertTrue(glued.options.quiet)
        XCTAssertEqual(glued.options.secrets, ["id=npmrc,src=" + folder + "/npmrc", "id=GH_TOKEN"])
        // buildx's type=env reads src= as the variable name.
        XCTAssertEqual(try BuildCommandLine.parse("docker build --secret type=env,id=token,src=GH_TOKEN -t a .", folder: folder).options.secrets,
                       ["id=token,env=GH_TOKEN"])
        XCTAssertEqual(glued.options.output, "type=local,dest=" + folder + "/out")
        XCTAssertNil(glued.options.problem)
        let tarred = try BuildCommandLine.parse("docker build -o type=tar,dest=../img.tar -t a .", folder: folder)
        XCTAssertEqual(tarred.options.output, "type=tar,dest=" + (folder as NSString).deletingLastPathComponent + "/img.tar")
        XCTAssertTrue(try BuildCommandLine.parse("docker build -o type=image,push=true -t a .", folder: folder).options.push)
        XCTAssertEqual(try BuildCommandLine.parse("docker build -o type=docker -t a .", folder: folder).options.output, "")
        let sized = try BuildCommandLine.parse("container build -c 8 -m 16G -a amd64 -a arm64 -t a .", folder: folder)
        XCTAssertEqual(sized.options.cpus, "8"); XCTAssertEqual(sized.options.memory, "16G")
        XCTAssertEqual(sized.options.platform, "linux/amd64,linux/arm64")
        XCTAssertEqual(try sized.options.arguments(), ["build", "--progress", "plain", "--tag", "a", "--platform", "linux/amd64,linux/arm64",
                                                       "--cpus", "8", "--memory", "16G", folder])
        // docker's -m and -c limit RUN steps, not the builder: left out rather than reinterpreted.
        let dockerSized = try BuildCommandLine.parse("docker build -m 2g -c 512 -t a .", folder: folder)
        XCTAssertEqual(dockerSized.options.memory, ""); XCTAssertEqual(dockerSized.options.cpus, "")
        XCTAssertEqual(dockerSized.notes, ["container build has no -m, -c; left out."])

        // Nothing is evaluated: chains are cut, variables stay literal and are pointed out.
        let chained = try BuildCommandLine.parse("docker build -t a:$VERSION . && docker push a:$VERSION; rm -rf /", folder: folder)
        XCTAssertEqual(chained.options.tags, ["a:$VERSION"])
        XCTAssertEqual(chained.notes.count, 2); XCTAssertNotNil(chained.options.problem)
        XCTAssertEqual(try BuildCommandLine.parse("build -t a ~", folder: "").options.context, NSHomeDirectory())
        XCTAssertEqual(try BuildCommandLine.parse("build app:dev /srv/app", folder: "").options.tags, ["app:dev"])

        // What can't become a container build.
        XCTAssertThrowsError(try BuildCommandLine.parse("docker run nginx", folder: folder))
        XCTAssertThrowsError(try BuildCommandLine.parse("docker build -t a https://github.com/x/y.git", folder: folder))
        XCTAssertThrowsError(try BuildCommandLine.parse("docker build -t a - < Dockerfile", folder: folder))
        XCTAssertThrowsError(try BuildCommandLine.parse("docker build -t a", folder: folder))
        XCTAssertThrowsError(try BuildCommandLine.parse("docker build --frobnicate -t a .", folder: folder))
        XCTAssertThrowsError(try BuildCommandLine.parse("docker build -t a . other", folder: folder))
        XCTAssertTrue(BuildCommandLine.recognizes("docker image build ."))
        XCTAssertFalse(BuildCommandLine.recognizes("docker ps"))
        XCTAssertFalse(BuildCommandLine.recognizes("web"))
        let stdinFile = try BuildCommandLine.parse("docker build -t a -f - .", folder: folder)
        XCTAssertEqual(stdinFile.options.dockerfile, "-"); XCTAssertNotNil(stdinFile.options.problem)

        // Checks before the CLI refuses: 16 KiB Dockerfiles, bad secrets, platforms, sizes, push with an export.
        var big = BuildOptions(context: folder); big.tags = ["a"]
        _ = fm.createFile(atPath: folder + "/Dockerfile", contents: Data(repeating: 0x41, count: 16 * 1024))
        XCTAssertTrue(big.problem?.contains("16 KiB") == true)
        _ = fm.createFile(atPath: folder + "/Dockerfile", contents: Data("FROM alpine\n".utf8))
        XCTAssertNil(big.problem)
        big.secrets = ["id=x,src=/nonexistent"]; XCTAssertNotNil(big.problem); big.secrets = []
        big.platform = "amd64"; XCTAssertNotNil(big.problem); big.platform = "linux/arm64/v8"; XCTAssertNil(big.problem)
        big.memory = "lots"; XCTAssertNotNil(big.problem); big.memory = ""
        big.push = true; big.output = "type=local,dest=/tmp/x"; XCTAssertNotNil(big.problem)
        big.push = false; big.output = "type=local"; XCTAssertNotNil(big.problem)
        XCTAssertEqual(BuildOptions.suggestedTag(for: "/Users/me/My App"), "local/my-app:dev")

        // Recent builds: newest first, one per folder and tags, matched by tag or folder.
        var a = BuildOptions(context: "/p/api"); a.tags = ["api:dev"]; a.debug = true
        var b = BuildOptions(context: "/p/web"); b.tags = ["web:dev"]
        var recent = RecentBuild.remember(a, in: [])
        recent = RecentBuild.remember(b, in: recent)
        recent = RecentBuild.remember(a, in: recent)
        XCTAssertEqual(recent.map(\.tag), ["api:dev", "web:dev"]); XCTAssertFalse(recent[0].options.debug)
        XCTAssertEqual(RecentBuild.match("", in: recent)?.tag, "api:dev")
        XCTAssertEqual(RecentBuild.match("web", in: recent)?.tag, "web:dev")
        XCTAssertNil(RecentBuild.match("zzz", in: recent))
        let decoded = try JSONDecoder().decode([RecentBuild].self, from: try JSONEncoder().encode(recent))
        XCTAssertEqual(decoded, recent)
        XCTAssertEqual(RecentBuild.remember(b, in: Array(repeating: RecentBuild(options: a), count: 1), limit: 1).map(\.tag), ["web:dev"])

        // The Deck's Build panel: folder + command, with a default command once a folder is chosen.
        let draft = SwitchboardBuildDraft(folder: folder)
        XCTAssertNil(draft.problem)
        XCTAssertEqual(draft.buildOptions()?.tags, [BuildOptions.suggestedTag(for: folder)])
        XCTAssertNotNil(SwitchboardBuildDraft(command: "docker build -t a .").problem)
        let pushing = SwitchboardBuildDraft(folder: folder, command: "docker build --push -t a:1 .")
        XCTAssertEqual(Array(pushing.previewTokens().suffix(7)), ["&&", "container", "image", "push", "--progress", "plain", "a:1"])
    }

    func testLegacyHarborMigration() throws {
        // Settings: only keys the new domain lacks are copied, once.
        XCTAssertEqual(LegacyMigration.keysToCopy(legacy: ["runtime": 1, "statsRetention": "7d", "migratedFromHarbor": true],
                                                  hasValue: { $0 == "statsRetention" }), ["runtime"])
        let suiteName = "arca-checks-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else { return XCTFail("no defaults suite") }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("30d", forKey: "statsRetention")
        let legacy: [String: Any] = ["statsRetention": "1d", "alertsCPUThreshold": 80, "buildFolder": "/work/app"]
        XCTAssertEqual(LegacyMigration.migrateDefaults(into: defaults, legacyDomains: [nil, legacy]), ["alertsCPUThreshold", "buildFolder"])
        XCTAssertEqual(defaults.string(forKey: "statsRetention"), "30d")
        XCTAssertEqual(defaults.integer(forKey: "alertsCPUThreshold"), 80)
        XCTAssertTrue(defaults.bool(forKey: LegacyMigration.defaultsMigratedKey))
        defaults.removeObject(forKey: "buildFolder")
        XCTAssertEqual(LegacyMigration.migrateDefaults(into: defaults, legacyDomains: [legacy]), [])
        XCTAssertNil(defaults.string(forKey: "buildFolder"))
        // No old domain still marks the migration done.
        let freshName = "arca-checks-\(UUID().uuidString)"
        guard let fresh = UserDefaults(suiteName: freshName) else { return XCTFail("no defaults suite") }
        defer { fresh.removePersistentDomain(forName: freshName) }
        XCTAssertEqual(LegacyMigration.migrateDefaults(into: fresh, legacyDomains: [nil, nil]), [])
        XCTAssertTrue(fresh.bool(forKey: LegacyMigration.defaultsMigratedKey))
        // dev.local.arca wins over Harbor: it already holds what it took over, and what was removed there stays removed.
        XCTAssertEqual(LegacyMigration.bundleIdentifier, "dev.aliver.arca")
        XCTAssertEqual(LegacyMigration.legacyBundleIdentifiers, ["dev.local.arca", "dev.local.harbor"])
        let renamedName = "arca-checks-\(UUID().uuidString)"
        guard let renamed = UserDefaults(suiteName: renamedName) else { return XCTFail("no defaults suite") }
        defer { renamed.removePersistentDomain(forName: renamedName) }
        let localArca: [String: Any] = ["statsRetention": "30d", "migratedFromHarbor": true, "migratedLegacyDefaults": true]
        let harbor: [String: Any] = ["statsRetention": "1d", "buildFolder": "/work/old"]
        XCTAssertEqual(LegacyMigration.migrateDefaults(into: renamed, legacyDomains: [localArca, harbor]), ["statsRetention"])
        XCTAssertEqual(renamed.string(forKey: "statsRetention"), "30d"); XCTAssertNil(renamed.string(forKey: "buildFolder"))
        XCTAssertNil(renamed.object(forKey: "migratedFromHarbor"))
        // An empty newer domain falls through to Harbor's.
        let harborOnlyName = "arca-checks-\(UUID().uuidString)"
        guard let harborOnly = UserDefaults(suiteName: harborOnlyName) else { return XCTFail("no defaults suite") }
        defer { harborOnly.removePersistentDomain(forName: harborOnlyName) }
        XCTAssertEqual(LegacyMigration.migrateDefaults(into: harborOnly, legacyDomains: [[:], harbor]), ["buildFolder", "statsRetention"])

        // Application Support/Harbor moves to Application Support/Arca with its WAL files.
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("arca-migration-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: base) }
        let folders = LegacyMigration.supportFolders(base: base)
        XCTAssertEqual(folders.legacy.lastPathComponent, "Harbor"); XCTAssertEqual(folders.current.lastPathComponent, "Arca")
        XCTAssertEqual(try LegacyMigration.migrateSupportFolder(from: folders.legacy, to: folders.current), [])
        try fm.createDirectory(at: folders.legacy, withIntermediateDirectories: true)
        for name in ["stats.sqlite", "stats.sqlite-wal", "stats.sqlite-shm"] {
            try Data(name.utf8).write(to: folders.legacy.appendingPathComponent(name))
        }
        XCTAssertEqual(try LegacyMigration.migrateSupportFolder(from: folders.legacy, to: folders.current),
                       ["stats.sqlite-shm", "stats.sqlite-wal", "stats.sqlite"])
        XCTAssertFalse(fm.fileExists(atPath: folders.legacy.path))
        XCTAssertEqual(try String(contentsOf: folders.current.appendingPathComponent("stats.sqlite-wal"), encoding: .utf8), "stats.sqlite-wal")
        // An Arca database that already exists is never replaced.
        try fm.createDirectory(at: folders.legacy, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: folders.legacy.appendingPathComponent("stats.sqlite"))
        XCTAssertEqual(try LegacyMigration.migrateSupportFolder(from: folders.legacy, to: folders.current), [])
        XCTAssertEqual(try String(contentsOf: folders.current.appendingPathComponent("stats.sqlite"), encoding: .utf8), "stats.sqlite")
        XCTAssertTrue(fm.fileExists(atPath: folders.legacy.appendingPathComponent("stats.sqlite").path))
        // A move that stopped halfway (the -wal already moved, the database not yet) finishes on the next launch,
        // and a leftover -wal with no database beside it is replaced by the old database's own.
        try fm.removeItem(at: folders.current)
        try fm.createDirectory(at: folders.current, withIntermediateDirectories: true)
        try Data("stale".utf8).write(to: folders.current.appendingPathComponent("stats.sqlite-wal"))
        try Data("wal".utf8).write(to: folders.legacy.appendingPathComponent("stats.sqlite-wal"))
        try Data("notes".utf8).write(to: folders.current.appendingPathComponent("notes.txt"))
        try Data("old notes".utf8).write(to: folders.legacy.appendingPathComponent("notes.txt"))
        XCTAssertEqual(try LegacyMigration.migrateSupportFolder(from: folders.legacy, to: folders.current),
                       ["stats.sqlite-wal", "stats.sqlite"])
        XCTAssertEqual(try String(contentsOf: folders.current.appendingPathComponent("stats.sqlite"), encoding: .utf8), "old")
        XCTAssertEqual(try String(contentsOf: folders.current.appendingPathComponent("stats.sqlite-wal"), encoding: .utf8), "wal")
        XCTAssertEqual(try String(contentsOf: folders.current.appendingPathComponent("notes.txt"), encoding: .utf8), "notes")
        XCTAssertTrue(fm.fileExists(atPath: folders.legacy.appendingPathComponent("notes.txt").path))

        // A Terminal docker link to the old helper still counts as the app's own, so it can be replaced.
        XCTAssertEqual(DockerCommand.helperName, "arca-cli")
        XCTAssertTrue(DockerCommand.isOurs("/Applications/Arca.app/Contents/MacOS/arca-cli"))
        XCTAssertTrue(DockerCommand.isOurs("/Applications/Arca.app/Contents/MacOS/arca-docker"))
        XCTAssertTrue(DockerCommand.isOurs("/Applications/Harbor.app/Contents/MacOS/harbor-docker"))
        XCTAssertFalse(DockerCommand.isOurs("/usr/local/bin/com.docker.cli"))
        XCTAssertTrue(DockerCommand.isLegacy("/Applications/Harbor.app/Contents/MacOS/harbor-docker"))
        XCTAssertTrue(DockerCommand.isLegacy("/Applications/Arca.app/Contents/MacOS/arca-docker"))
        XCTAssertFalse(DockerCommand.isLegacy("/Applications/Arca.app/Contents/MacOS/arca-cli"))
        XCTAssertEqual(DockerCommand.installTarget(home: "/Users/me", isWritableFolder: { _ in true },
                                                   linkTarget: { $0 == "/opt/homebrew/bin/docker" ? "/Applications/Harbor.app/Contents/MacOS/harbor-docker" : nil },
                                                   exists: { $0 == "/opt/homebrew/bin/docker" }), "/opt/homebrew/bin/docker")
    }

    func testDockerCommandRoutes() throws {
        let folder = "/work/app"
        guard case .build(let line) = try DockerCommand.route(["build", "-t", "app:dev", "--build-arg", "TOKEN", "."],
                                                              folder: folder, environment: ["TOKEN": "s3"]) else { return XCTFail("not a build") }
        XCTAssertEqual(line.options.context, folder); XCTAssertEqual(line.options.buildArgs, ["TOKEN=s3"])
        XCTAssertEqual(line.options.progress, "auto")
        // An unset --build-arg KEY is left out, as docker does; the builder would otherwise set it to "".
        guard case .build(let unset) = try DockerCommand.route(["build", "--build-arg", "TOKEN", "."], folder: folder, environment: [:])
        else { return XCTFail("not a build") }
        XCTAssertEqual(unset.options.buildArgs, []); XCTAssertEqual(unset.notes.count, 1)
        XCTAssertEqual(line.options.commandArguments(), ["build", "--progress", "auto", "--tag", "app:dev", "--build-arg", "TOKEN=s3", folder])
        guard case .build(let ttyLine) = try DockerCommand.route(["buildx", "build", "--progress", "plain", "-f", "-", "."], folder: folder, environment: [:])
        else { return XCTFail("not a build") }
        XCTAssertEqual(ttyLine.options.progress, "plain"); XCTAssertEqual(ttyLine.options.dockerfile, "-")
        guard case .build = try DockerCommand.route(["image", "build", "."], folder: folder, environment: [:]) else { return XCTFail("not a build") }
        func arca(_ docker: [String]) throws -> [String]? {
            guard case .arca(let args, _) = try DockerCommand.route(docker, folder: folder, environment: [:]) else { return nil }
            return args
        }
        XCTAssertEqual(try arca(["push", "registry.example.com/a:1"]), ["image", "push", "registry.example.com/a:1"])
        XCTAssertEqual(try arca(["image", "push", "--platform=linux/amd64", "a:1"]), ["image", "push", "--platform", "linux/amd64", "a:1"])
        XCTAssertEqual(try arca(["tag", "a:1", "b:2"]), ["image", "tag", "a:1", "b:2"])
        XCTAssertThrowsError(try DockerCommand.route(["push", "--all-tags", "a"], folder: folder, environment: [:]))
        XCTAssertEqual(try arca(["build", "--help"]), ["build", "--help"])
        XCTAssertEqual(try DockerCommand.route([], folder: folder, environment: [:]), .help)
        XCTAssertEqual(try DockerCommand.route(["--help"], folder: folder, environment: [:]), .help)
        let links = ["/opt/homebrew/bin/docker": "/Applications/Arca.app/Contents/MacOS/arca-docker",
                     "/usr/local/bin/docker": "/Applications/Docker.app/Contents/Resources/bin/docker"]

        // Install where the user can write and docker is free (or already Arca's); never over another docker.
        let home = "/Users/me"
        XCTAssertEqual(DockerCommand.installTarget(home: home, isWritableFolder: { $0 == "/opt/homebrew/bin" }, linkTarget: { _ in nil }, exists: { _ in false }),
                       "/opt/homebrew/bin/docker")
        XCTAssertEqual(DockerCommand.installTarget(home: home, isWritableFolder: { _ in true }, linkTarget: { links[$0] },
                                                   exists: { links[$0] != nil }), "/opt/homebrew/bin/docker")
        XCTAssertEqual(DockerCommand.installTarget(home: home, isWritableFolder: { $0 != "/opt/homebrew/bin" }, linkTarget: { links[$0] },
                                                   exists: { links[$0] != nil }), home + "/.local/bin/docker")
        // Every spot taken by another docker (a symlink in ~/.local/bin included): nowhere to install.
        let taken = ["/opt/homebrew/bin/docker": "/opt/homebrew/Cellar/docker/27.0/bin/docker",
                     "/usr/local/bin/docker": "/Applications/Docker.app/Contents/Resources/bin/docker",
                     home + "/.local/bin/docker": "/Users/me/.colima/bin/docker"]
        XCTAssertNil(DockerCommand.installTarget(home: home, isWritableFolder: { _ in true }, linkTarget: { taken[$0] }, exists: { taken[$0] != nil }))
        XCTAssertEqual(DockerCommand.installedLink(home: home, linkTarget: { links[$0] }), "/opt/homebrew/bin/docker")
        XCTAssertNil(DockerCommand.installedLink(home: home, linkTarget: { _ in nil }))
    }

    func testDockerTranslationsAndListings() throws {
        let folder = "/work/app"
        func route(_ docker: [String]) throws -> DockerCommand.Route { try DockerCommand.route(docker, folder: folder, environment: [:]) }
        func arca(_ docker: [String]) throws -> [String]? {
            guard case .arca(let args, _) = try route(docker) else { return nil }
            return args
        }
        func notes(_ docker: [String]) throws -> [String] {
            guard case .arca(_, let notes) = try route(docker) else { return [] }
            return notes
        }
        // run: docker-only options are named and left out, Apple Container's own pass, the command after the image is untouched.
        let run = ["run", "-d", "--restart", "always", "-h", "web", "--cpus", "1.5", "-p", "8080:80", "--name", "web",
                   "nginx:alpine", "sh", "-c", "x --restart"]
        XCTAssertEqual(try arca(run), ["run", "-d", "--cpus", "2", "-p", "8080:80", "--name", "web", "nginx:alpine", "sh", "-c", "x --restart"])
        XCTAssertEqual(try notes(run).count, 3)
        XCTAssertEqual(try arca(["container", "create", "--net=back", "--privileged", "alpine"]), ["create", "--network", "back", "--privileged", "alpine"])
        // docker's default network is Apple Container's `default`; host and container: networks don't exist.
        XCTAssertEqual(try arca(["run", "--network", "bridge", "--net=bridge,alias=web.shop", "alpine"]),
                       ["run", "--network", "default", "--network", "default,alias=web.shop", "alpine"])
        XCTAssertThrowsError(try route(["run", "--network=host", "nginx"]))
        XCTAssertThrowsError(try route(["run", "--net", "container:web", "nginx"]))
        XCTAssertThrowsError(try route(["run", "-P", "nginx"]))
        XCTAssertThrowsError(try route(["run", "--add-host", "a:1.2.3.4", "nginx"]))
        // The arca layer still reads the result (--privileged, --size, …).
        let expanded = try ArcaCLI.route(try XCTUnwrap(try arca(["run", "--privileged", "alpine"])), defaults: CLIDefaults(), environment: [:])
        XCTAssertEqual(expanded.route, .container(["run"] + RunFlags.privilegedArguments + ["alpine"]))

        XCTAssertEqual(try arca(["rm", "-fv", "a", "b"]), ["delete", "--force", "a", "b"])
        XCTAssertEqual(try notes(["rm", "-v", "a"]).count, 1)
        XCTAssertEqual(try arca(["rmi", "-f", "a:1"]), ["image", "delete", "a:1"])
        XCTAssertEqual(try arca(["image", "rm", "a:1"]), ["image", "delete", "a:1"])
        XCTAssertEqual(try arca(["logs", "--tail", "20", "-f", "web"]), ["logs", "-n", "20", "-f", "web"])
        XCTAssertEqual(try arca(["logs", "--tail=all", "web"]), ["logs", "web"])
        XCTAssertThrowsError(try route(["logs", "--since", "1h", "web"]))
        XCTAssertThrowsError(try route(["logs", "a", "b"]))
        XCTAssertEqual(try arca(["stop", "--time", "3", "a", "b"]), ["stop", "-t", "3", "a", "b"])
        // docker waits 10 seconds before killing, container stop only 5.
        XCTAssertEqual(try arca(["stop", "a"]), ["stop", "-t", "10", "a"])
        XCTAssertEqual(try route(["restart", "a"]), .restart(stop: ["-t", "10"], names: ["a"]))
        XCTAssertEqual(try route(["restart", "-t", "2", "a", "b"]), .restart(stop: ["-t", "2"], names: ["a", "b"]))
        XCTAssertEqual(DockerCommand.restartCommands(stop: ["-t", "2"], names: ["a", "b"]),
                       [["stop", "-t", "2", "a"], ["start", "a"], ["stop", "-t", "2", "b"], ["start", "b"]])
        // A container run with --rm (options.json in its bundle) is deleted by its stop, so restart refuses it up front.
        XCTAssertEqual(DockerCommand.createOptionsPath(appRoot: "/Users/me/Library/Application Support/com.apple.container", id: "web"),
                       "/Users/me/Library/Application Support/com.apple.container/containers/web/options.json")
        XCTAssertTrue(DockerCommand.autoRemoves(optionsJSON: Data(#"{"autoRemove":true}"#.utf8)))
        XCTAssertFalse(DockerCommand.autoRemoves(optionsJSON: Data(#"{"autoRemove":false,"rootFsOverride":null}"#.utf8)))
        XCTAssertFalse(DockerCommand.autoRemoves(optionsJSON: nil))
        XCTAssertNil(DockerCommand.restartRefusal(autoRemoving: []))
        XCTAssertTrue(DockerCommand.restartRefusal(autoRemoving: ["web"])?.contains("web was run with --rm") == true)
        XCTAssertEqual(try route(["start", "a", "b"]), .steps([["start", "a"], ["start", "b"]]))
        XCTAssertEqual(try arca(["start", "-ai", "a"]), ["start", "-a", "-i", "a"])
        XCTAssertThrowsError(try route(["start", "-a", "a", "b"]))
        XCTAssertEqual(try arca(["exec", "-it", "web", "sh"]), ["exec", "-it", "web", "sh"])
        XCTAssertEqual(try arca(["cp", "-a", "./f", "web:/tmp/f"]), ["copy", "./f", "web:/tmp/f"])
        XCTAssertThrowsError(try route(["cp", "web:/etc", "-"]))
        XCTAssertEqual(try arca(["stats", "--no-stream", "-a"]), ["stats", "--no-stream"])
        XCTAssertThrowsError(try route(["stats", "--format", "{{.Name}}"]))

        // inspect: --type picks the command; without it the engine's container list decides.
        XCTAssertEqual(try arca(["inspect", "--type", "image", "nginx"]), ["image", "inspect", "nginx"])
        XCTAssertEqual(try arca(["volume", "inspect", "data"]), ["volume", "inspect", "data"])
        XCTAssertEqual(try route(["inspect", "web"]), .inspect(["web"]))
        XCTAssertThrowsError(try route(["inspect", "-f", "{{.State}}", "web"]))
        XCTAssertEqual(try DockerCommand.inspectArguments(["web", "db"], containers: ["web", "db", "x"]), ["inspect", "web", "db"])
        XCTAssertEqual(try DockerCommand.inspectArguments(["nginx"], containers: ["web"]), ["image", "inspect", "nginx"])
        XCTAssertThrowsError(try DockerCommand.inspectArguments(["web", "nginx"], containers: ["web"]))

        // Prunes go through arca prune, which lists and asks; image prune without -a stays dangling-only.
        XCTAssertEqual(try arca(["system", "prune", "-af", "--volumes"]), ["prune", "--all", "-f", "--volumes"])
        XCTAssertEqual(try arca(["system", "prune", "--filter", "until=24h"]), ["prune", "--older-than", "24h"])
        XCTAssertThrowsError(try route(["system", "prune", "--filter", "label=x"]))
        // Prunes that delete at once ask first, as docker does, unless -f.
        XCTAssertEqual(try route(["image", "prune"]), .confirm(question: "WARNING! This will remove all dangling images.", command: ["image", "prune"]))
        XCTAssertEqual(try arca(["image", "prune", "-f"]), ["image", "prune"])
        guard case .confirm(_, ["network", "prune"]) = try route(["network", "prune"]) else { return XCTFail("network prune asks") }
        XCTAssertEqual(try arca(["network", "prune", "--force"]), ["network", "prune"])
        XCTAssertEqual(try notes(["builder", "prune"]).count, 1)
        XCTAssertEqual(try notes(["system", "prune"]).count, 2)
        XCTAssertEqual(try notes(["system", "prune", "-a"]).count, 1)
        // Settings names other dockers beside Arca's link; the link itself and an older helper don't count.
        let beside = ["/usr/local/bin/docker": "/Applications/OrbStack.app/Contents/MacOS/xbin/docker",
                      "/opt/homebrew/bin/docker": "/Applications/Arca.app/Contents/MacOS/arca-cli",
                      "/Users/me/.local/bin/docker": "/Applications/Harbor.app/Contents/MacOS/harbor-docker"]
        XCTAssertEqual(DockerCommand.otherCommands(home: "/Users/me", linkTarget: { beside[$0] }, exists: { beside[$0] != nil || $0 == "/usr/bin/docker" }),
                       ["/usr/local/bin/docker", "/usr/bin/docker"])
        XCTAssertEqual(try arca(["image", "prune", "-a", "-f"]), ["prune", "--images", "-f"])
        XCTAssertEqual(try arca(["container", "prune", "-f"]), ["prune", "--containers", "-f"])
        XCTAssertEqual(try arca(["volume", "prune", "-f"]), ["prune", "--volumes", "-f"])
        XCTAssertEqual(try arca(["builder", "prune"]), ["prune", "--build-cache"])

        XCTAssertEqual(try arca(["volume", "create", "--name", "data", "-d", "local", "--opt=journal=none"]), ["volume", "create", "--opt", "journal=none", "data"])
        XCTAssertThrowsError(try route(["volume", "create", "-d", "nfs", "x"]))
        XCTAssertEqual(try arca(["volume", "ls", "-q"]), ["volume", "list", "-q"])
        XCTAssertEqual(try arca(["network", "create", "-d", "bridge", "--subnet", "192.168.100.0/24", "back"]),
                       ["network", "create", "--subnet", "192.168.100.0/24", "back"])
        XCTAssertEqual(try arca(["network", "create", "--subnet", "fd00:1::/64", "--subnet=10.9.0.0/24", "dual"]),
                       ["network", "create", "--subnet-v6", "fd00:1::/64", "--subnet", "10.9.0.0/24", "dual"])
        XCTAssertEqual(try arca(["network", "rm", "back"]), ["network", "delete", "back"])
        XCTAssertThrowsError(try route(["network", "connect", "back", "web"]))
        XCTAssertEqual(try arca(["login", "-u", "me", "--password-stdin"]), ["registry", "login", "--username", "me", "--password-stdin", "docker.io"])
        XCTAssertThrowsError(try route(["login", "-p", "secret"]))
        XCTAssertEqual(try arca(["logout", "ghcr.io"]), ["registry", "logout", "ghcr.io"])
        XCTAssertEqual(try arca(["compose", "-p", "shop", "up", "-d"]), ["compose", "-p", "shop", "up", "-d"])
        XCTAssertEqual(try arca(["pull", "-q", "nginx"]), ["pull", "nginx"])
        XCTAssertEqual(try arca(["save", "-o", "x.tar", "nginx"]), ["image", "save", "-o", "x.tar", "nginx"])
        XCTAssertEqual(try arca(["version"]), ["--version"])
        XCTAssertEqual(try arca(["--version"]), ["--version"])
        XCTAssertEqual(try arca(["info"]), ["system", "status"])
        XCTAssertEqual(try route(["port", "web", "80"]), .port(container: "web", privatePort: "80"))
        // Docker's own global options: harmless ones are dropped, a daemon address is refused.
        guard case .ps = try route(["-D", "--context", "default", "ps"]) else { return XCTFail("not ps") }
        XCTAssertThrowsError(try route(["-H", "tcp://1.2.3.4:2375", "ps"]))
        XCTAssertThrowsError(try route(["--context", "orbstack", "ps"]))
        // Nothing is handed to another docker: commands Apple Container can't do fail with the reason.
        for command in ["pause", "top", "attach", "wait", "events", "swarm", "buildx"] { XCTAssertThrowsError(try route([command, "x"])) }
        XCTAssertThrowsError(try route(["frobnicate"]))
        guard case .text = try route(["ps", "--help"]) else { return XCTFail("ps --help") }
        XCTAssertEqual(ArcaCLI.dockerArguments(["-n", "docker", "ps"])?.globals, ["-n"])
        XCTAssertEqual(ArcaCLI.dockerArguments(["-n", "docker", "ps"])?.docker, ["ps"])
        XCTAssertNil(ArcaCLI.dockerArguments(["ps"]))

        // docker ps, read from container list rows.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let utc = TimeZone(identifier: "UTC")!
        var webDetails = ContainerDetails()
        webDetails.created = now.addingTimeInterval(-7200); webDetails.started = now.addingTimeInterval(-3000)
        webDetails.command = ["/docker-entrypoint.sh", "nginx", "-g", "daemon off;"]
        webDetails.labels = ["tier": "front", "com.arca.compose.project": "shop"]
        webDetails.networks = [.init(name: "default")]
        webDetails.mounts = [.init(kind: "volume", source: "html", destination: "/usr/share/nginx/html", readOnly: true)]
        let web = ContainerRow(id: "web", name: "web", image: "docker.io/library/nginx:alpine", state: "running", status: "", ports: "",
                               portMappings: [PortMapping(hostPort: 8080, containerPort: 80)], details: webDetails)
        var dbDetails = ContainerDetails()
        dbDetails.created = now.addingTimeInterval(-86_400 * 3); dbDetails.started = now.addingTimeInterval(-86_400)
        dbDetails.command = ["postgres"]
        let db = ContainerRow(id: "db", name: "db", image: "docker.io/library/postgres:17", state: "stopped", status: "", ports: "", details: dbDetails)
        var newDetails = ContainerDetails(); newDetails.created = now.addingTimeInterval(-30)
        let fresh = ContainerRow(id: "fresh", name: "fresh", image: "ghcr.io/acme/tool:1", state: "stopped", status: "", ports: "", details: newDetails)
        let rows = [db, web, fresh]

        let table = try DockerPS.parse([]).render(rows, now: now, timeZone: utc)
        XCTAssertEqual(table, """
            CONTAINER ID   IMAGE                            COMMAND                  CREATED       STATUS          PORTS                  NAMES
            web            docker.io/library/nginx:alpine   "/docker-entrypoint.…"   2 hours ago   Up 50 minutes   0.0.0.0:8080->80/tcp   web
            """)
        XCTAssertEqual(try DockerPS.parse(["-aq"]).render(rows, now: now), "fresh\nweb\ndb")
        XCTAssertEqual(try DockerPS.parse(["-a", "--format", "{{.Names}}: {{.Status}} ({{.State}})"]).render(rows, now: now),
                       "fresh: Created (created)\nweb: Up 50 minutes (running)\ndb: Exited (exited)")
        XCTAssertEqual(try DockerPS.parse(["-q", "-f", "status=exited"]).render(rows, now: now), "db")
        XCTAssertEqual(try DockerPS.parse(["-aq", "-f", "ancestor=nginx"]).render(rows, now: now), "web")
        XCTAssertEqual(try DockerPS.parse(["-aq", "-f", "label=tier=front", "-f", "network=default"]).render(rows, now: now), "web")
        XCTAssertEqual(try DockerPS.parse(["-q", "-n", "2"]).render(rows, now: now), "fresh\nweb")
        XCTAssertEqual(try DockerPS.parse(["-ql"]).render(rows, now: now), "fresh")
        XCTAssertEqual(try DockerPS.parse(["--format", "{{.Label \"tier\"}}|{{.Mounts}}|{{.LocalVolumes}}|{{.Networks}}"]).render(rows, now: now),
                       "front|html|1|default")
        XCTAssertEqual(try DockerPS.parse(["--no-trunc", "--format", "{{.Command}}"]).render(rows, now: now),
                       "\"/docker-entrypoint.sh nginx -g daemon off;\"")
        XCTAssertEqual(try DockerPS.parse(["--format", "table {{.Names}}\\t{{.RunningFor}}"]).render(rows, now: now),
                       "NAMES     CREATED\nweb       2 hours ago")
        let jsonLine = try DockerPS.parse(["--format", "json"]).render(rows, now: now, timeZone: utc)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(jsonLine.utf8)) as? [String: String])
        XCTAssertEqual(object["Names"], "web"); XCTAssertEqual(object["State"], "running"); XCTAssertEqual(object["Ports"], "0.0.0.0:8080->80/tcp")
        XCTAssertTrue(object["CreatedAt"]?.hasPrefix("2027-01-15 06:00:00 +0000 ") == true)   // then the zone's abbreviation
        XCTAssertTrue(jsonLine.hasPrefix("{\"Command\":"))   // keys sorted, as Go writes a map
        XCTAssertEqual(try DockerPS.parse(["--format", "{{json .Names}}"]).render(rows, now: now), "\"web\"")
        XCTAssertThrowsError(try DockerPS.parse(["--format", "{{if .Names}}x{{end}}"]))
        XCTAssertThrowsError(try DockerPS.parse(["--format", "{{.Nope}}"]))
        XCTAssertThrowsError(try DockerPS.parse(["-f", "before=web"]))

        XCTAssertEqual(DockerTime.human(0.5), "Less than a second")
        XCTAssertEqual(DockerTime.human(61), "About a minute")
        XCTAssertEqual(DockerTime.human(3500), "58 minutes")
        XCTAssertEqual(DockerTime.human(5400), "2 hours")
        XCTAssertEqual(DockerTime.human(86_400 * 3), "3 days")
        XCTAssertEqual(DockerTime.human(86_400 * 20), "2 weeks")
        XCTAssertEqual(DockerTime.size(187_300_000), "187MB")
        XCTAssertEqual(DockerTime.size(7_800_000), "7.8MB")
        XCTAssertEqual(DockerTime.size(1_234_000_000), "1.23GB")
        XCTAssertEqual(DockerTime.size(512), "512B")

        // docker images.
        let nginx = ImageRow(reference: "docker.io/library/nginx:alpine", repository: "docker.io/library/nginx", tag: "alpine",
                             digest: "sha256:0123456789abcdef0123", size: "", sizeBytes: 21_400_000, created: now.addingTimeInterval(-86_400 * 10))
        let tool = ImageRow(reference: "ghcr.io/acme/tool:1", repository: "ghcr.io/acme/tool", tag: "1", digest: "sha256:fedcba9876543210ff",
                            size: "", sizeBytes: 1_234_000_000, created: now.addingTimeInterval(-7200))
        let dangling = ImageRow(reference: "sha256:aaaabbbbccccdddd", repository: "sha256", tag: "<none>", digest: "sha256:aaaabbbbccccdddd",
                                size: "", sizeBytes: nil, created: nil)
        let images = [nginx, tool, dangling]
        XCTAssertEqual(try DockerImages.parse([]).render(images, containers: rows, now: now), """
            REPOSITORY          TAG       IMAGE ID       CREATED       SIZE
            ghcr.io/acme/tool   1         fedcba987654   2 hours ago   1.23GB
            nginx               alpine    0123456789ab   10 days ago   21.4MB
            <none>              <none>    aaaabbbbcccc   N/A           N/A
            """)
        XCTAssertEqual(try DockerImages.parse(["-q", "nginx"]).render(images, containers: rows, now: now), "nginx:alpine")
        XCTAssertEqual(try DockerImages.parse(["-q", "-f", "dangling=true"]).render(images, containers: rows, now: now), "sha256:aaaabbbbccccdddd")
        XCTAssertEqual(try DockerImages.parse(["-q", "-f", "reference=ghcr.io/*/*"]).render(images, containers: rows, now: now), "ghcr.io/acme/tool:1")
        XCTAssertEqual(try DockerImages.parse(["-q", "-f", "reference=*"]).render(images, containers: rows, now: now), "nginx:alpine")
        XCTAssertEqual(try DockerImages.parse(["--format", "{{.Repository}}:{{.Tag}} {{.Containers}}", "nginx:alpine"])
                        .render(images, containers: rows, now: now), "nginx:alpine 1")
        XCTAssertEqual(try DockerImages.parse(["--digests", "--format", "table"]).format, try DockerImages.parse(["--digests"]).format)
        XCTAssertThrowsError(try DockerImages.parse(["-f", "label=x"]))

        // docker port.
        XCTAssertEqual(try DockerPort.render(web, privatePort: nil), "80/tcp -> 0.0.0.0:8080")
        XCTAssertEqual(try DockerPort.render(web, privatePort: "80/tcp"), "0.0.0.0:8080")
        XCTAssertThrowsError(try DockerPort.render(web, privatePort: "443")); XCTAssertThrowsError(try DockerPort.render(web, privatePort: "/"))
        // A published range (-p 127.0.0.1:8000-8002:9000-9002/udp) is one mapping with a count.
        let range = PortMapping(hostAddress: "127.0.0.1", hostPort: 8000, containerPort: 9000, transport: "udp", count: 3)
        let ranged = ContainerRow(id: "r", name: "r", image: "x", state: "running", status: "", ports: "", portMappings: [range])
        XCTAssertEqual(DockerPS.port(range), "127.0.0.1:8000-8002->9000-9002/udp")
        XCTAssertEqual(range.label, "8000-8002 → 9000-9002/udp")
        XCTAssertEqual(try DockerPort.render(ranged, privatePort: "9001/udp"), "127.0.0.1:8001")
        XCTAssertEqual(try DockerPort.render(ranged, privatePort: nil).split(separator: "\n").count, 3)
        XCTAssertEqual(DockerFormat.tabulate(["A\tBB", "CCCCCCCCCCCC\tD"]), "A" + String(repeating: " ", count: 14) + "BB\nCCCCCCCCCCCC   D")
    }

    func testArcaCLIRoutesAndRunFlags() throws {
        let rm = CLIDefaults(removeWhenStopped: true)
        func route(_ args: [String], _ defaults: CLIDefaults = CLIDefaults(), env: [String: String] = [:]) throws -> ArcaCLI.Invocation {
            try ArcaCLI.route(args, defaults: defaults, environment: env, hostArchitecture: "arm64")
        }
        // Arca's flags before the image expand into container flags; the default --rm is added with a note.
        let run = try route(["-n", "run", "--privileged", "--sysctl", "net.ipv4.ip_forward=1", "--size", "small", "alpine", "sh"], rm)
        XCTAssertTrue(run.globals.dryRun); XCTAssertTrue(run.translated); XCTAssertEqual(run.notes.count, 1)
        XCTAssertEqual(run.route, .container(["run", "--cap-add", "ALL", "--read-only-path", "NONE", "--masked-path", "NONE",
                                              "--kernel-arg", "sysctl.net.ipv4.ip_forward=1", "--cpus", "2", "--memory", "1g", "--rm", "alpine", "sh"]))
        // Explicit --memory wins over the preset, --keep drops the default --rm, value flags keep their values.
        XCTAssertEqual(try route(["create", "-m", "2g", "--size=large", "--keep", "-e", "A=1", "nginx"], rm).route,
                       .container(["create", "-m", "2g", "-e", "A=1", "--cpus", "8", "nginx"]))
        // Nothing after the image is read, --help passes through, and an explicit --rm is not doubled.
        let untouched = try route(["run", "alpine", "--privileged"])
        XCTAssertEqual(untouched.route, .container(["run", "alpine", "--privileged"])); XCTAssertFalse(untouched.translated)
        XCTAssertEqual(try route(["run", "--help"], rm).route, .container(["run", "--help"]))
        XCTAssertEqual(try route(["run", "--rm", "-it", "alpine"], rm).route, .container(["run", "--rm", "-it", "alpine"]))
        XCTAssertThrowsError(try route(["run", "--keep", "--rm", "alpine"]))
        XCTAssertThrowsError(try route(["run", "--size", "huge", "alpine"]))
        XCTAssertThrowsError(try route(["run", "--sysctl"]))
        XCTAssertThrowsError(try route(["run", "--privileged=yes", "alpine"]))
        // `--` ends the options: additions go before it, never into the command after the image.
        XCTAssertEqual(try route(["run", "--privileged", "--", "alpine", "sh"]).route,
                       .container(["run", "--cap-add", "ALL", "--read-only-path", "NONE", "--masked-path", "NONE", "--", "alpine", "sh"]))
        // A short-flag group ending in a value option keeps its value, so later Arca flags are still read.
        XCTAssertEqual(try route(["run", "-dp", "8080:80", "--size", "tiny", "nginx"]).route,
                       .container(["run", "-dp", "8080:80", "--cpus", "1", "--memory", "512m", "nginx"]))
        XCTAssertEqual(try route(["run", "-it", "--keep", "alpine"]).route, .container(["run", "-it", "alpine"]))

        // sysctl: slashes become dots, values with spaces are quoted, per-interface keys become all + default.
        XCTAssertEqual(try RunFlags.sysctlArguments("net/core/somaxconn=1024").0, ["--kernel-arg", "sysctl.net.core.somaxconn=1024"])
        XCTAssertEqual(try RunFlags.sysctlArguments("net.ipv4.ping_group_range=0 2147483647").0,
                       ["--kernel-arg", "sysctl.net.ipv4.ping_group_range=\"0 2147483647\""])
        let iface = try RunFlags.sysctlArguments("net.ipv4.conf.eth0.rp_filter=2")
        XCTAssertEqual(iface.0, ["--kernel-arg", "sysctl.net.ipv4.conf.all.rp_filter=2", "--kernel-arg", "sysctl.net.ipv4.conf.default.rp_filter=2"])
        XCTAssertNotNil(iface.1)
        XCTAssertNil(try RunFlags.sysctlArguments("net.ipv4.conf.all.forwarding=1").1)
        // neigh has no `all` table, only `default`.
        XCTAssertEqual(try RunFlags.sysctlArguments("net.ipv4.neigh.eth0.gc_stale_time=120").0,
                       ["--kernel-arg", "sysctl.net.ipv4.neigh.default.gc_stale_time=120"])
        XCTAssertThrowsError(try RunFlags.sysctlArguments("swappiness=10"))
        XCTAssertThrowsError(try RunFlags.sysctlArguments("vm.swappiness"))
        XCTAssertThrowsError(try RunFlags.sysctlArguments("vm.swappiness="))
        XCTAssertThrowsError(try RunFlags.sysctlArguments("kernel.hostname=a\"b"))

        // pull: only this Mac's platform unless a platform is chosen, all platforms are asked for, or a default exists.
        XCTAssertEqual(try route(["pull", "alpine"]).route, .container(["image", "pull", "--platform", "linux/arm64", "alpine"]))
        XCTAssertEqual(try route(["image", "pull", "alpine"]).route, .container(["image", "pull", "--platform", "linux/arm64", "alpine"]))
        XCTAssertEqual(try route(["i", "pull", "--all-platforms", "alpine"]).route, .container(["i", "pull", "alpine"]))
        XCTAssertEqual(try route(["pull", "--platform=linux/amd64", "alpine"]).route, .container(["image", "pull", "--platform=linux/amd64", "alpine"]))
        XCTAssertEqual(try route(["pull", "--arch", "amd64", "alpine"]).route, .container(["image", "pull", "--arch", "amd64", "alpine"]))
        XCTAssertEqual(try route(["pull", "alpine"], env: ["CONTAINER_DEFAULT_PLATFORM": "linux/amd64"]).route, .container(["image", "pull", "alpine"]))
        XCTAssertEqual(try route(["pull", "alpine"], CLIDefaults(pullAllPlatforms: true)).route, .container(["image", "pull", "alpine"]))
        XCTAssertEqual(try route(["image", "list"]).route, .container(["image", "list"]))
        XCTAssertEqual(PullPolicy.appArguments(reference: "redis:7", defaults: CLIDefaults(), hostArchitecture: "amd64"),
                       ["image", "pull", "--platform", "linux/amd64", "redis:7"])
        XCTAssertEqual(PullPolicy.appPlatform(defaults: CLIDefaults(), hostArchitecture: "arm64"), "linux/arm64")
        XCTAssertNil(PullPolicy.appPlatform(defaults: CLIDefaults(pullAllPlatforms: true)))

        // Everything else goes to container unchanged.
        XCTAssertEqual(try route(["logs", "-f", "web"]).route, .container(["logs", "-f", "web"]))
        XCTAssertEqual(try route([]).route, .help)
        XCTAssertEqual(try route(["-q"]).route, .help)
        XCTAssertEqual(try route(["help", "run"]).route, .container(["help", "run"]))
        XCTAssertEqual(try route(["--version"]).route, .version)
        XCTAssertTrue(try route(["-q", "ls"]).globals.quiet)

        // prune options and durations.
        XCTAssertEqual(try route(["prune"]).route, .prune(PruneOptions(containers: true)))
        XCTAssertEqual(try route(["prune", "--help"]).route, .help)
        // --all leaves volumes to an explicit --volumes; --older-than always includes containers; -n works after prune too.
        XCTAssertEqual(try PruneOptions.parse(["--all", "--older-than", "7d", "-f"]),
                       PruneOptions(containers: true, images: true, buildCache: true, olderThan: 7 * 86_400, force: true))
        XCTAssertEqual(try PruneOptions.parse(["--older-than=12h", "--images"]), PruneOptions(containers: true, images: true, olderThan: 12 * 3600))
        let dryPrune = try route(["prune", "-n", "--volumes"])
        XCTAssertTrue(dryPrune.globals.dryRun); XCTAssertEqual(dryPrune.route, .prune(PruneOptions(volumes: true)))
        XCTAssertThrowsError(try PruneOptions.parse(["--everything"]))
        XCTAssertThrowsError(try PruneOptions.parse(["--older-than", "soon"]))
        XCTAssertEqual(PruneOptions.parseDuration("2w"), 1_209_600)
        XCTAssertEqual(PruneOptions.parseDuration("30m"), 1800)
        XCTAssertNil(PruneOptions.parseDuration("7")); XCTAssertNil(PruneOptions.parseDuration("0d"))

        // Defaults: app preferences, then ARCA_PLATFORM / ARCA_RM overrides; bad presets fall back to the built-in ones.
        let presets = String(decoding: try JSONEncoder().encode([SizePreset(name: "gpu", cpus: 6, memory: "12g")]), as: UTF8.self)
        let loaded = CLIDefaults.load({ ["cliPullAllPlatforms": true, "cliSizePresets": presets][$0] }, environment: ["ARCA_RM": "1"])
        XCTAssertEqual(loaded, CLIDefaults(pullAllPlatforms: true, removeWhenStopped: true, sizePresets: [SizePreset(name: "gpu", cpus: 6, memory: "12g")]))
        let overridden = CLIDefaults.load({ ["cliPullAllPlatforms": true, "cliRemoveWhenStopped": true, "cliSizePresets": "[{\"name\":\"Bad Name\",\"cpus\":1,\"memory\":\"1g\"}]"][$0] },
                                          environment: ["ARCA_PLATFORM": "native", "ARCA_RM": "no"])
        XCTAssertEqual(overridden, CLIDefaults())
        XCTAssertNil(SizePreset(name: "tiny", cpus: 1, memory: "512m").problem)
        XCTAssertNotNil(SizePreset(name: "tiny", cpus: 1, memory: "512").problem)
        XCTAssertNotNil(SizePreset(name: "tiny", cpus: 0, memory: "1g").problem)

        // The CLI binary and the old helper both count as Arca's own links; an arca link installs like docker's.
        XCTAssertTrue(DockerCommand.isArcaExecutable("/Applications/Arca.app/Contents/MacOS/" + DockerCommand.helperName))
        XCTAssertTrue(DockerCommand.isArcaExecutable("/Applications/Arca.app/Contents/MacOS/arca-docker"))
        XCTAssertTrue(DockerCommand.isArcaExecutable("/Applications/Harbor.app/Contents/MacOS/harbor-docker"))
        XCTAssertTrue(DockerCommand.isLegacy("/Applications/Harbor.app/Contents/MacOS/harbor-docker"))
        XCTAssertFalse(DockerCommand.isLegacy("/Applications/Arca.app/Contents/MacOS/" + DockerCommand.helperName))
        XCTAssertFalse(DockerCommand.isArcaExecutable("/usr/local/bin/docker"))
        XCTAssertEqual(DockerCommand.installTarget(name: "arca", home: "/Users/me", isWritableFolder: { _ in true },
                                                   linkTarget: { _ in nil }, exists: { _ in false }), "/opt/homebrew/bin/arca")
    }

    func testStatsQueryUsageAndMemoryAuto() throws {
        // Durations and times for --since/--until/--every.
        XCTAssertEqual(StatsQuery.parseDuration("10s"), 10); XCTAssertEqual(StatsQuery.parseDuration("90m"), 5_400)
        XCTAssertEqual(StatsQuery.parseDuration("7d"), 604_800); XCTAssertNil(StatsQuery.parseDuration("7x"))
        XCTAssertNil(StatsQuery.parseDuration("-1h")); XCTAssertEqual(StatsQuery.formatDuration(300), "5m")
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_766_224_800) // 2025-12-20 10:00:00 UTC
        XCTAssertEqual(StatsTimeSpec.parse("24h")?.resolve(now: now, calendar: utc), now.addingTimeInterval(-86_400))
        XCTAssertEqual(StatsTimeSpec.parse("2025-12-20T08:30")?.resolve(now: now, calendar: utc), now.addingTimeInterval(-5_400))
        XCTAssertEqual(StatsTimeSpec.parse("2025-12-20 08:30:15")?.resolve(now: now, calendar: utc), now.addingTimeInterval(-5_385))
        XCTAssertEqual(StatsTimeSpec.parse("2025-12-19")?.resolve(now: now, calendar: utc), now.addingTimeInterval(-122_400))
        XCTAssertEqual(StatsTimeSpec.parse("09:00")?.resolve(now: now, calendar: utc), now.addingTimeInterval(-3_600))
        XCTAssertEqual(StatsTimeSpec.parse("2025-12-20T09:00:00+01:00")?.resolve(now: now), now.addingTimeInterval(-7_200))
        XCTAssertNil(StatsTimeSpec.parse("yesterday")); XCTAssertNil(StatsTimeSpec.parse("2025-13-01"))
        XCTAssertNil(StatsTimeSpec.parse("25:00")); XCTAssertNil(StatsTimeSpec.parse("2025-02-30")?.resolve(now: now, calendar: utc))

        // Without history options, `arca stats` is container's live stats; with them, a history read.
        func route(_ args: [String], advisor: (String) -> MemoryAdvice.Resolution? = { _ in nil }) throws -> ArcaCLI.Invocation {
            try ArcaCLI.route(args, defaults: CLIDefaults(), environment: [:], hostArchitecture: "arm64", memoryAdvisor: advisor)
        }
        XCTAssertEqual(try route(["stats", "web", "--no-stream", "--format", "json"]).route, .container(["stats", "web", "--no-stream", "--format", "json"]))
        XCTAssertEqual(try route(["stats"]).route, .container(["stats"]))
        guard case .stats(let read) = try route(["stats", "web", "db", "--since", "24h", "--every=1m", "--fields", "mem,cpu", "--format", "csv", "--run", "all"]).route
        else { return XCTFail("stats history route") }
        XCTAssertEqual(read.containers, ["web", "db"]); XCTAssertEqual(read.since, .ago(86_400)); XCTAssertEqual(read.every, 60)
        XCTAssertEqual(read.fields, [.cpu, .mem]); XCTAssertEqual(read.format, .csv); XCTAssertEqual(read.run, .all)
        guard case .stats(let csvOnly) = try route(["stats", "web", "--format=csv"]).route else { return XCTFail("csv is history") }
        XCTAssertNil(csvOnly.since); XCTAssertFalse(csvOnly.summary)
        guard case .stats(let watch) = try route(["stats", "web", "--watch", "--interval", "1s", "--for", "6h"]).route else { return XCTFail("watch") }
        XCTAssertTrue(watch.watch); XCTAssertEqual(watch.interval, 1); XCTAssertEqual(watch.watchFor, 21_600)
        XCTAssertThrowsError(try route(["stats", "--watch"]))
        XCTAssertThrowsError(try route(["stats", "web", "--watch", "--since", "1h"]))
        XCTAssertThrowsError(try route(["stats", "web", "--interval", "1s", "--since", "1h"]))
        XCTAssertThrowsError(try route(["stats", "web", "--since", "soon"]))
        XCTAssertThrowsError(try route(["stats", "web", "--fields", "gpu"]))
        XCTAssertThrowsError(try route(["stats", "web", "--every", "0.4"]))
        XCTAssertThrowsError(try route(["stats", "web", "--summary", "--format", "xml"]))
        XCTAssertEqual(try route(["stats", "--help"]).route, .text(StatsOptions.usage))
        guard case .usage(let usage) = try route(["usage", "--since", "3d", "--peak", "web"]).route else { return XCTFail("usage") }
        XCTAssertEqual(usage.since, .ago(259_200)); XCTAssertTrue(usage.peak); XCTAssertEqual(usage.containers, ["web"])
        XCTAssertThrowsError(try route(["usage", "--format", "csv"]))

        // --memory auto: from the name's history, or the default (or preset) memory with a note.
        let advisor: (String) -> MemoryAdvice.Resolution? = { $0 == "web" ? MemoryAdvice.resolve(peakBytes: 600 << 20) : nil }
        let auto = try route(["run", "--memory", "auto", "--name", "web", "nginx"], advisor: advisor)
        XCTAssertEqual(auto.route, .container(["run", "--name", "web", "--memory", "768m", "nginx"])); XCTAssertEqual(auto.notes.count, 1)
        let inline = try route(["run", "--name=web", "-m", "auto", "--size", "large", "nginx"], advisor: advisor)
        XCTAssertEqual(inline.route, .container(["run", "--name=web", "--memory", "768m", "--cpus", "8", "nginx"]))
        let unknown = try route(["run", "--memory=auto", "--name", "db", "--size", "small", "postgres"], advisor: advisor)
        XCTAssertEqual(unknown.route, .container(["run", "--name", "db", "--cpus", "2", "--memory", "1g", "postgres"]))
        XCTAssertTrue(unknown.notes[0].contains("small"))
        XCTAssertEqual(try route(["run", "-m", "auto", "alpine"], advisor: advisor).route, .container(["run", "alpine"]))
        XCTAssertThrowsError(try route(["run", "-m", "auto", "--memory", "1g", "alpine"]))
        XCTAssertEqual(try route(["run", "alpine", "-m", "auto"]).route, .container(["run", "alpine", "-m", "auto"]))

        // Suggested limits: peak × 1.25, rounded up to 256 MiB, at least 512 MiB.
        XCTAssertEqual(MemoryAdvice.suggest(peakBytes: 600 << 20), 768 << 20)
        XCTAssertEqual(MemoryAdvice.suggest(peakBytes: 100 << 20), 512 << 20)
        XCTAssertEqual(MemoryAdvice.suggest(peakBytes: 1_638 << 20), 2_048 << 20)
        XCTAssertEqual(MemoryAdvice.flag(2 << 30), "2g"); XCTAssertEqual(MemoryAdvice.flag(1_280 << 20), "1280m")
        XCTAssertNil(MemoryAdvice.resolve(peakBytes: nil)); XCTAssertNil(MemoryAdvice.resolve(peakBytes: 0))
        // A peak near the limit may be page cache: --memory auto keeps the limit instead of growing it every run.
        let nearLimit = try XCTUnwrap(MemoryAdvice.resolve(peakBytes: 1_900 << 20, limitBytes: 2 << 30))
        XCTAssertEqual(nearLimit.memory, "2g"); XCTAssertTrue(nearLimit.keptLimit); XCTAssertTrue(nearLimit.note(name: "db").contains("page cache"))
        XCTAssertEqual(MemoryAdvice.resolve(peakBytes: 1_000 << 20, limitBytes: 2 << 30)?.memory, "1280m")
        XCTAssertEqual(MemoryAdvice.advise(peakBytes: 1_900 << 20, limitBytes: 2 << 30, workingSetBytes: 300 << 20).bytes, 512 << 20)
        XCTAssertEqual(MemoryAdvice.advise(peakBytes: 1_900 << 20, limitBytes: 2 << 30, workingSetBytes: 1_800 << 20).bytes, 2_304 << 20)

        // Finest rows: raw where it exists, then 1-minute, then 5-minute buckets; overlapping buckets are dropped.
        let t0: Int64 = 1_766_200_000 - (1_766_200_000 % 300)
        func sample(_ t: Int64, mem: UInt64, rx: UInt64, cpu: Double) -> StatsSample {
            StatsSample(containerID: "web", timestamp: Date(timeIntervalSince1970: TimeInterval(t)), cpuPercent: cpu,
                        memoryUsageBytes: mem, memoryLimitBytes: 4 << 30, networkRxBytes: rx, numProcesses: 5)
        }
        let raw: [StatsSample] = (0..<6).map { (i: Int) -> StatsSample in
            let mem: UInt64 = UInt64(100 + i) << 20
            return sample(t0 + 600 + Int64(i) * 10, mem: mem, rx: UInt64(i) * 10_000, cpu: Double(i) * 10)
        }
        let minute = [StatsMinuteBucket(containerID: "web", bucketStart: t0 + 540, sampleCount: 6, cpuAvg: 5, cpuMax: 9,
                                        memoryAvgBytes: 90 << 20, memoryMaxBytes: 95 << 20),
                      StatsMinuteBucket(containerID: "web", bucketStart: t0 + 600, sampleCount: 6, cpuAvg: 25, cpuMax: 50,
                                        memoryAvgBytes: 102 << 20, memoryMaxBytes: 105 << 20)]
        let five = [StatsMinuteBucket(containerID: "web", bucketStart: t0, sampleCount: 30, cpuAvg: 1, cpuMax: 80,
                                      memoryAvgBytes: 80 << 20, memoryMaxBytes: 300 << 20),
                    StatsMinuteBucket(containerID: "web", bucketStart: t0 + 300, sampleCount: 30, cpuAvg: 2, cpuMax: 3,
                                      memoryAvgBytes: 85 << 20, memoryMaxBytes: 88 << 20)]
        let set = StatsHistorySet(containerID: "web", runs: [Date(timeIntervalSince1970: TimeInterval(t0 + 560)), Date(timeIntervalSince1970: 1)],
                                  raw: raw, minute: minute, fiveMinute: five)
        let rows = set.finestRows()
        XCTAssertEqual(rows.map(\.tier), [.fiveMinute, .minute, .raw, .raw, .raw, .raw, .raw, .raw])
        XCTAssertNil(rows[2].netRx); XCTAssertEqual(rows[3].netRx, 1_000)
        // The 5-minute bucket at t0+300 overlaps the minute at t0+540, so it is left out.
        XCTAssertEqual(rows[0].start.timeIntervalSince1970, TimeInterval(t0))
        XCTAssertEqual(set.runStart(.latest)?.timeIntervalSince1970, TimeInterval(t0 + 560)); XCTAssertNil(set.runStart(.all))
        let from = Date(timeIntervalSince1970: TimeInterval(t0)), until = Date(timeIntervalSince1970: TimeInterval(t0 + 3_600))
        XCTAssertEqual(StatsQuery.window(rows, from: from, until: until, runStart: set.runStart(.all)).count, 8)
        XCTAssertEqual(StatsQuery.window(rows, from: from, until: until, runStart: set.runStart(.latest)).count, 6)

        // Aggregation weights averages by samples and keeps the largest maximum.
        let merged = StatsQuery.aggregate(Array(rows[1...]), every: 300, timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].samples, 6); XCTAssertEqual(merged[0].tier, .minute)
        XCTAssertEqual(merged[1].samples, 6); XCTAssertEqual(merged[1].cpuAvg, 25); XCTAssertEqual(merged[1].cpuMax, 50)
        XCTAssertEqual(merged[1].memMax, 105 << 20); XCTAssertEqual(merged[1].memAvg, 107_479_040); XCTAssertEqual(merged[1].memLimit, 4 << 30)
        XCTAssertEqual(merged[1].start.timeIntervalSince1970, TimeInterval(t0 + 600)); XCTAssertEqual(merged[1].seconds, 300)
        XCTAssertEqual(StatsQuery.autoEvery(window: 3_600, finest: .raw), 60)
        XCTAssertEqual(StatsQuery.autoEvery(window: 600, finest: .raw), 5)
        XCTAssertEqual(StatsQuery.autoEvery(window: 600, finest: .raw, finestSeconds: 10), 10)
        XCTAssertEqual(StatsQuery.autoEvery(window: 600, finest: .fiveMinute), 300)
        XCTAssertEqual(StatsQuery.autoEvery(window: 604_800, finest: .raw), 3 * 3600)

        // Percentiles are sample-weighted; summaries flag averaged tiers.
        XCTAssertEqual(StatsQuery.percentile((1...100).map { (Double($0), 1) }, 0.95), 95)
        XCTAssertEqual(StatsQuery.percentile([(1, 1), (50, 99)], 0.95), 50)
        XCTAssertNil(StatsQuery.percentile([], 0.95))
        let rawSummary = StatsSummary.make(containerID: "web", rows: Array(rows[2...]))
        XCTAssertEqual(rawSummary.tier, .raw); XCTAssertEqual(rawSummary.samples, 6); XCTAssertEqual(rawSummary.memLimit, 4 << 30)
        let mem = try XCTUnwrap(rawSummary.line(.mem))
        XCTAssertEqual(mem.min, Double(100 << 20)); XCTAssertEqual(mem.max, Double(105 << 20)); XCTAssertEqual(mem.p95, Double(105 << 20))
        XCTAssertEqual(rawSummary.line(.cpu)?.avg, 25); XCTAssertNil(rawSummary.line(.blkRead))
        XCTAssertEqual(rawSummary.line(.netRx)?.avg, 1_000); XCTAssertEqual(rawSummary.line(.pids)?.max, 5)
        let mixed = StatsSummary.make(containerID: "web", rows: rows, fields: [.mem])
        XCTAssertEqual(mixed.tier, .fiveMinute); XCTAssertEqual(mixed.lines.map(\.metric), [.mem]); XCTAssertEqual(mixed.line(.mem)?.max, Double(300 << 20))
        let summaryCSV = StatsFormatter.summaryCSV([mixed]).split(separator: "\n").map(String.init)
        XCTAssertEqual(summaryCSV[0], "container,metric,min,avg,max,p95,samples,resolution")
        XCTAssertTrue(summaryCSV[1].hasPrefix("web,mem,")); XCTAssertTrue(summaryCSV[1].contains(",\(300 << 20),"))
        XCTAssertFalse(summaryCSV[1].contains("e+")); XCTAssertTrue(summaryCSV[1].hasSuffix(",\(mixed.samples),5-minute averages"))

        // Usage lines: the exact cgroup peak wins when larger; savings against the limit.
        let line = try XCTUnwrap(UsageLine.make(summary: rawSummary))
        XCTAssertEqual(line.suggestedBytes, 512 << 20); XCTAssertEqual(line.savingBytes, Int64((4 << 30) - (512 << 20)))
        XCTAssertFalse(line.peakIsExact)
        let exact = try XCTUnwrap(UsageLine.make(summary: rawSummary, cgroup: CgroupPeaks(memoryBytes: 900 << 20)))
        XCTAssertEqual(exact.peakBytes, 900 << 20); XCTAssertTrue(exact.peakIsExact); XCTAssertEqual(exact.suggestedBytes, 1_280 << 20)
        let report = UsageReport.table([exact])
        XCTAssertTrue(report.contains("1280m")); XCTAssertTrue(report.contains("frees")); XCTAssertTrue(report.contains("--memory 1280m --name web"))
        XCTAssertEqual(UsageReport.json([exact])[0]["suggested_memory"] as? String, "1280m")

        // csv and json rows.
        let utcZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(StatsFormatter.csvHeader([.cpu, .pids]), "container,time,seconds,samples,cpu_avg,cpu_max,pids_avg,pids_max")
        XCTAssertEqual(StatsFormatter.csvLine(container: "a,b", row: rows[3], fields: [.cpu, .net], timeZone: utcZone),
                       "\"a,b\",2025-12-20T03:15:10Z,10,1,10,10,1000,")
        let object = StatsFormatter.jsonObject(container: "web", row: rows[3], fields: [.mem], timeZone: utcZone)
        XCTAssertEqual(StatsFormatter.jsonLine(["cpu": StatsFormatter.jsonNumber(26.71), "n": StatsFormatter.jsonNumber(3)]), #"{"cpu":26.71,"n":3}"#)
        XCTAssertEqual(MemoryAdvice.advise(peakBytes: 2 << 20, limitBytes: 200 << 20).bytes, 200 << 20)
        XCTAssertEqual(MemoryAdvice.advise(peakBytes: 2 << 20, limitBytes: 4 << 30).bytes, 512 << 20)
        XCTAssertEqual(try ArcaCLI.route(["pull", "amd64/busybox"], defaults: CLIDefaults(), environment: [:], hostArchitecture: "arm64").hintOnFailure?
            .contains("arca pull --platform linux/amd64 amd64/busybox"), true)
        XCTAssertNil(try ArcaCLI.route(["pull", "--platform", "linux/amd64", "x"], defaults: CLIDefaults(), environment: [:], hostArchitecture: "arm64").hintOnFailure)
        XCTAssertEqual(object["mem_max"] as? Int64, Int64(101 << 20)); XCTAssertTrue(object["cpu_avg"] == nil)
        XCTAssertTrue(StatsFormatter.summaryTable([rawSummary], peaks: ["web": CgroupPeaks(memoryBytes: 200 << 20, pids: 9)]).contains("exact peak 200M"))
        XCTAssertEqual(StatsFormatter.table(["A", "B"], [["x", "1"], ["yy", "22"]]), "A    B\nx    1\nyy  22")

        // cgroup peaks and --watch rates.
        XCTAssertEqual(CgroupPeaks.parse("734003200\n17\n"), CgroupPeaks(memoryBytes: 734_003_200, pids: 17))
        let stat = try XCTUnwrap(CgroupPeaks.parse("734003200\n17\n524288000\nanon 104857600\nfile 400000000\ninactive_file 300000000\n"))
        XCTAssertEqual(stat.currentBytes, 524_288_000); XCTAssertEqual(stat.workingSetBytes, 104_857_600)
        XCTAssertEqual(CgroupPeaks(currentBytes: 500, inactiveFileBytes: 200).workingSetBytes, 300)
        XCTAssertNil(CgroupPeaks(memoryBytes: 1).workingSetBytes)
        // A container whose peak is page cache at its limit: usage keeps the limit, or follows anon when --peak read it.
        let cached = StatsSummary.make(containerID: "pg", rows: [StatsRow(start: Date(timeIntervalSince1970: 0), seconds: 10, memAvg: 1_950 << 20, memLimit: 2 << 30)])
        let cachedLine = try XCTUnwrap(UsageLine.make(summary: cached))
        XCTAssertTrue(cachedLine.nearLimit); XCTAssertEqual(cachedLine.suggestedBytes, 2 << 30); XCTAssertEqual(cachedLine.savingBytes, 0)
        XCTAssertTrue(UsageReport.table([cachedLine]).contains("near limit (incl. cache)"))
        let anonLine = try XCTUnwrap(UsageLine.make(summary: cached, cgroup: CgroupPeaks(memoryBytes: 2 << 30, anonBytes: 200 << 20)))
        XCTAssertEqual(anonLine.suggestedBytes, 512 << 20); XCTAssertTrue(UsageReport.table([anonLine]).contains("NO CACHE"))
        XCTAssertNil(CgroupPeaks.parse("cat: can't open\n"))
        XCTAssertEqual(CgroupPeaks.command(container: "web"), ["exec", "web", "cat", "/sys/fs/cgroup/memory.peak", "/sys/fs/cgroup/pids.peak",
                                                                    "/sys/fs/cgroup/memory.current", "/sys/fs/cgroup/memory.stat"])
        var watchState = StatsWatchState()
        let first = watchState.ingest(try NativeParser.stats(#"[{"id":"web","memoryUsageBytes":1,"networkRxBytes":100}]"#), at: Date(timeIntervalSince1970: 100))
        XCTAssertNil(first[0].1.netRx)
        let second = watchState.ingest(try NativeParser.stats(#"[{"id":"web","memoryUsageBytes":1,"networkRxBytes":300}]"#),
                                       at: Date(timeIntervalSince1970: 102), interval: 2)
        XCTAssertEqual(second[0].1.netRx, 100); XCTAssertEqual(second[0].1.seconds, 2)
    }

    func testComposeFileLoading() throws {
        // Values that would overflow whole numbers, and aliases that expand without end, are refused, not a crash.
        func load(_ yaml: String) throws -> ComposeProject {
            try ComposeLoader.load(text: yaml, file: "/p/compose.yaml", directory: "/p", projectName: nil, environment: [:], dotEnv: nil)
        }
        for value in ["cpus: inf", "cpus: 1e30", "stop_grace_period: inf", "stop_grace_period: nan", "stop_grace_period: 1e30",
                      "mem_limit: -5", "mem_limit: infg", "mem_limit: -2g"] {
            XCTAssertThrowsError(try load("services: {web: {image: nginx, \(value)}}"))
        }
        for (value, memory) in [("9223372036854775807", "8796093022208m"), ("1048576", "1m"), ("1048577", "2m"), ("1.5g", "1.5g")] {
            XCTAssertEqual(try load("services: {web: {image: nginx, mem_limit: \(value)}}").services.first?.memory, memory)
        }
        XCTAssertEqual(try load("services: {web: {image: nginx, stop_grace_period: 1m30s}}").services.first?.stopGracePeriod, 90)
        let bomb = "a: &a [x,x,x,x,x,x,x,x,x,x]\n" + zip("bcdefghi", "abcdefgh").map { new, old in
            "\(new): &\(new) [" + Array(repeating: "*\(old)", count: 10).joined(separator: ",") + "]\n"
        }.joined()
        XCTAssertThrowsError(try ComposeValue.parse(bomb))
        // Interpolation: defaults, required, alternatives, $$ and nesting; .env loses to the environment.
        let lookup: (String) -> String? = { ["A": "1", "EMPTY": ""][$0] }
        XCTAssertEqual(try ComposeInterpolation.apply("x$A-${A}-${B:-two}-${EMPTY:-d}-${EMPTY-d}-$${A}", lookup: lookup), "x1-1-two-d--${A}")
        XCTAssertEqual(try ComposeInterpolation.apply("${A:+set}${B:+no}${B:-${A}}", lookup: lookup), "set1")
        XCTAssertThrowsError(try ComposeInterpolation.apply("${B:?need B}", lookup: lookup))
        let env = ComposeInterpolation.parseEnvFile("# c\nexport K=v\nQ=\"a b\"\nS='$x'\nBARE\n")
        XCTAssertEqual(env.map(\.key), ["K", "Q", "S", "BARE"])
        XCTAssertEqual(env.map { $0.value ?? "nil" }, ["v", "a b", "$x", "nil"])

        let text = """
        x-base: &base
          image: alpine:${TAG:-3.21}
          environment: [MODE=base]
        services:
          app:
            <<: *base
            command: echo "hello world"
            ports: ["127.0.0.1:8080:80", "9000:9000/udp"]
            volumes: ["./data:/data:ro", "cache:/cache", {type: tmpfs, target: /tmp}]
            depends_on: [db]
            restart: always
          db:
            image: postgres:17
            environment: {POSTGRES_PASSWORD: $PW, EMPTY: null}
            profiles: [full]
        volumes:
          cache: {}
        """
        let project = try ComposeLoader.load(text: text, file: "/w/My App/compose.yaml", directory: "/w/My App", projectName: nil,
                                             environment: ["PW": "env"], dotEnv: "PW=dotenv\nTAG=3.20\n")
        XCTAssertEqual(project.name, "my-app")
        let app = try XCTUnwrap(project.service("app"))
        XCTAssertEqual(app.image, "alpine:3.20")
        XCTAssertEqual(app.command, ["echo", "hello world"])
        XCTAssertEqual(app.environment, ["MODE=base"])
        XCTAssertEqual(app.ports, ["127.0.0.1:8080:80", "9000:9000/udp"])
        XCTAssertEqual(app.mounts, [.bind(source: "/w/My App/data", target: "/data", readOnly: true),
                                    .volume(key: "cache", target: "/cache", readOnly: false), .tmpfs(target: "/tmp")])
        XCTAssertEqual(app.dependsOn.map(\.service), ["db"])
        XCTAssertEqual(project.service("db")?.environment, ["POSTGRES_PASSWORD=env", "EMPTY"])
        XCTAssertEqual(project.volume("cache")?.name, "my-app_cache")
        XCTAssertEqual(project.network("default")?.name, "my-app_default")
        XCTAssertTrue(project.warnings.contains { $0.contains("restart") })
        let pg = try ComposeLoader.load(text: "services:\n  db: {image: postgres:17, volumes: [\"d:/var/lib/postgresql/data\"]}\nvolumes: {d: {}}\n",
                                        file: "c.yaml", directory: "/w", projectName: "p", environment: [:], dotEnv: nil)
        XCTAssertTrue(pg.warnings.contains { $0.contains("PGDATA") })

        // What 1.8.0 can't do is refused, not dropped.
        func refuses(_ service: String) {
            XCTAssertThrowsError(try ComposeLoader.load(text: "services:\n  a:\n    image: x\n" + service, file: "c.yaml", directory: "/w",
                                                        projectName: "p", environment: [:], dotEnv: nil))
        }
        refuses("    network_mode: \"service:b\"\n")
        refuses("    pid: host\n")
        refuses("    devices: [\"/dev/kvm\"]\n")
        refuses("    ports: [\"80\"]\n")
        refuses("    volumes: [\"/data\"]\n")
        refuses("    networks:\n      n:\n        ipv4_address: 10.0.0.5\nnetworks:\n  n: {}\n")
        refuses("    secrets: [token]\n")
        refuses("    deploy: {replicas: 0}\n")
        refuses("  A: {image: x}\n")
        refuses("    container_name: \"-bad\"\n")
        XCTAssertThrowsError(try ComposeLoader.load(text: "services:\n  a: {image: x}\n", file: "c.yaml", directory: "/w",
                                                    projectName: "!!", environment: [:], dotEnv: nil))

        // Project name order as in docker compose: -p, COMPOSE_PROJECT_NAME (environment or .env), name:, folder.
        let named = "name: fromfile\nservices:\n  a: {image: x}\n"
        XCTAssertEqual(try ComposeLoader.load(text: named, file: "/w/c.yaml", directory: "/w", projectName: nil,
                                              environment: ["COMPOSE_PROJECT_NAME": "fromenv"], dotEnv: nil).name, "fromenv")
        XCTAssertEqual(try ComposeLoader.load(text: named, file: "/w/c.yaml", directory: "/w", projectName: nil,
                                              environment: [:], dotEnv: "COMPOSE_PROJECT_NAME=dotenv\n").name, "dotenv")
        XCTAssertEqual(try ComposeLoader.load(text: named, file: "/w/c.yaml", directory: "/w", projectName: "flag",
                                              environment: ["COMPOSE_PROJECT_NAME": "fromenv"], dotEnv: nil).name, "flag")
        XCTAssertEqual(try ComposeLoader.load(text: named, file: "/w/c.yaml", directory: "/w", projectName: nil,
                                              environment: [:], dotEnv: nil).name, "fromfile")

        // External networks and volumes without name: are their key as is, not <project>_<key>.
        let external = """
        services:
          a: {image: x, networks: [proxy, shared], volumes: ["certs:/certs", "data:/data"]}
        networks:
          proxy: {external: true}
          shared: {external: true, name: edge}
        volumes:
          certs: {external: true}
          data: {}
        """
        let ext = try ComposeLoader.load(text: external, file: "/w/c.yaml", directory: "/w", projectName: "p", environment: [:], dotEnv: nil)
        XCTAssertEqual(ext.network("proxy")?.name, "proxy")
        XCTAssertEqual(ext.network("shared")?.name, "edge")
        XCTAssertEqual(ext.volume("certs")?.name, "certs")
        XCTAssertEqual(ext.volume("data")?.name, "p_data")
    }

    func testComposePlans() throws {
        let webDB = """
        name: demo
        services:
          web:
            image: nginx:1.27
            ports: ["8080:80"]
            depends_on:
              db: {condition: service_healthy}
              migrate: {condition: service_completed_successfully}
            volumes: ["./site:/usr/share/nginx/html:ro"]
            stop_grace_period: 20s
          migrate:
            image: alpine:3.21
            command: ["true"]
            depends_on: [db]
          db:
            image: postgres:17
            volumes: ["pgdata:/var/lib/postgresql/data"]
            healthcheck: {test: ["CMD-SHELL", "pg_isready"], interval: 5s, retries: 3}
        volumes:
          pgdata:
        """
        let project = try ComposeLoader.load(text: webDB, file: "/w/compose.yaml", directory: "/w", projectName: nil,
                                             environment: [:], dotEnv: nil)
        XCTAssertEqual(try ComposePlanner.order(project, services: [], profiles: []).map(\.name), ["db", "migrate", "web"])
        XCTAssertEqual(try ComposePlanner.order(project, services: ["migrate"], profiles: []).map(\.name), ["db", "migrate"])
        let noFolders: (String) -> (exists: Bool, isFolder: Bool) = { _ in (false, false) }
        let plan = try ComposePlanner.up(project, state: ComposeState(), fileExists: noFolders)
        XCTAssertEqual(plan.steps.map(\.summary), ["Create network demo_default", "Create volume demo_pgdata", "Create folder /w/site",
                                                   "Start demo-db", "Wait for demo-db to be healthy", "Run demo-migrate to completion",
                                                   "Start demo-web"])
        let db = plan.steps[3].arguments
        XCTAssertEqual(Array(db.prefix(4)), ["run", "--detach", "--name", "demo-db"])
        XCTAssertTrue(db.contains("demo_default,alias=db.demo") && db.contains("--dns-search"))
        XCTAssertTrue(db.contains("type=volume,source=demo_pgdata,target=/var/lib/postgresql/data"))
        XCTAssertEqual(plan.steps[4].kind, .waitHealthy(container: "demo-db", test: ["sh", "-c", "pg_isready"], interval: 2, checkTimeout: 30, timeout: 30))
        XCTAssertEqual(plan.steps[5].kind, .runToCompletion)
        XCTAssertFalse(plan.steps[5].arguments.contains("--detach"))
        XCTAssertTrue(plan.steps[6].arguments.contains("8080:80"))
        XCTAssertThrowsError(try ComposePlanner.up(project, state: ComposeState(), fileExists: { _ in (true, false) }))
        // The engine's default DNS domain and search list follow the project (--dns-search replaces them).
        let withDNS = try ComposePlanner.up(project, state: ComposeState(dnsDefaults: ContainerDNSDefaults(domain: "test", searchDomains: ["corp.example"])),
                                            fileExists: noFolders)
        let searches = withDNS.steps[3].arguments.enumerated().filter { $0.offset > 0 && withDNS.steps[3].arguments[$0.offset - 1] == "--dns-search" }.map(\.element)
        XCTAssertEqual(searches, ["demo", "corp.example", "test"])
        // A project network whose subnet changed in the file isn't reused silently.
        var moved = try ComposeLoader.load(text: "services:\n  a: {image: x, networks: [n]}\nnetworks:\n  n: {ipam: {config: [{subnet: 192.168.9.0/24}]}}\n",
                                           file: "/p/c.yaml", directory: "/p", projectName: "p", environment: [:], dotEnv: nil)
        let old = ComposeState(networks: [NetworkRecord(name: "p_n", subnet: "192.168.8.0/24", labels: [ComposeLabels.project: "p"])])
        XCTAssertThrowsError(try ComposePlanner.up(moved, state: old, fileExists: noFolders))
        moved.networks[0].subnets = ["192.168.8.0/24"]
        XCTAssertEqual(try ComposePlanner.up(moved, state: old, fileExists: noFolders).steps.first?.summary, "Start p-a")

        // A second up: unchanged containers are kept (a stopped one is started), a changed one is recreated.
        func row(_ service: String, running: Bool, hash: String) -> ContainerRow {
            var details = ContainerDetails()
            details.labels = [ComposeLabels.project: "demo", ComposeLabels.service: service, ComposeLabels.configHash: hash]
            return ContainerRow(id: "demo-\(service)", name: "demo-\(service)", image: "", state: running ? "running" : "stopped",
                                status: "", ports: "", details: details)
        }
        let dbHash = try ComposePlanner.runArguments(try XCTUnwrap(project.service("db")), project: project).hash
        let webHash = try ComposePlanner.runArguments(try XCTUnwrap(project.service("web")), project: project).hash
        XCTAssertEqual(dbHash, try ComposePlanner.runArguments(try XCTUnwrap(project.service("db")), project: project, detach: false).hash)
        let network = NetworkRecord(name: "demo_default", labels: [ComposeLabels.project: "demo"])
        let volume = VolumeRecord(name: "demo_pgdata", labels: [ComposeLabels.project: "demo"])
        let state = ComposeState(containers: [row("db", running: false, hash: dbHash), row("web", running: true, hash: "old"),
                                              row("migrate", running: false, hash: "x"), row("gone", running: false, hash: "x")],
                                 networks: [network], volumes: [volume])
        let again = try ComposePlanner.up(project, state: state, fileExists: { _ in (true, true) })
        XCTAssertEqual(again.steps.map(\.summary), ["Start demo-db", "Wait for demo-db to be healthy",
                                                    "Recreate demo-migrate (its configuration changed)", "Run demo-migrate to completion",
                                                    "Recreate demo-web (its configuration changed)", "Start demo-web"])
        XCTAssertEqual(again.orphans, ["demo-gone"])
        var force = ComposeUpOptions(); force.forceRecreate = true; force.removeOrphans = true
        let forced = try ComposePlanner.up(project, state: state, options: force, fileExists: { _ in (true, true) })
        XCTAssertEqual(forced.steps.first?.arguments, ["delete", "--force", "demo-db"])
        XCTAssertEqual(forced.steps.last?.arguments, ["delete", "--force", "demo-gone"])
        _ = webHash

        // Names owned by another project, or someone else's container, stop the plan.
        let foreign = ComposeState(networks: [NetworkRecord(name: "demo_default", labels: [ComposeLabels.project: "other"])])
        XCTAssertThrowsError(try ComposePlanner.up(project, state: foreign, fileExists: { _ in (true, true) }))
        let squatter = ComposeState(containers: [ContainerRow(id: "demo-db", name: "demo-db", image: "", state: "stopped", status: "", ports: "")])
        XCTAssertThrowsError(try ComposePlanner.up(project, state: squatter, fileExists: { _ in (true, true) }))

        // down: stop with the longest grace period, delete, then networks; volumes only with -v.
        let down = ComposePlanner.down(project: "demo", state: state, file: project)
        XCTAssertEqual(down.commands, [["stop", "--time", "20", "demo-web"], ["delete", "--force", "demo-db", "demo-web", "demo-migrate", "demo-gone"],
                                       ["network", "delete", "demo_default"]])
        XCTAssertTrue(down.notes.first?.contains("demo_pgdata") ?? false)
        XCTAssertEqual(ComposePlanner.down(project: "demo", state: state, file: nil, options: .init(volumes: true, timeout: 3)).commands.last,
                       ["volume", "delete", "demo_pgdata"])

        // The three-segment topology: client — left — router — right — server, router forwarding.
        let topology = """
        services:
          client: {image: alpine:3.21, command: sleep infinity, networks: [left]}
          router:
            image: alpine:3.21
            command: sleep infinity
            cap_add: [NET_ADMIN]
            sysctls: {net.ipv4.ip_forward: 1}
            networks: [left, right]
          server:
            image: nginx:1.27
            networks:
              right: {aliases: [web]}
        networks:
          left: {ipam: {config: [{subnet: 192.168.50.0/24}]}}
          right: {internal: true, ipam: {config: [{subnet: 192.168.60.0/24}]}}
        """
        let lab = try ComposeLoader.load(text: topology, file: "/x/lab/compose.yaml", directory: "/x/lab", projectName: nil,
                                         environment: [:], dotEnv: nil)
        let labPlan = try ComposePlanner.up(lab, state: ComposeState(), fileExists: noFolders)
        XCTAssertEqual(labPlan.commands[0], ["network", "create", "--label", "com.arca.compose.project=lab", "--label", "com.arca.compose.network=left",
                                             "--subnet", "192.168.50.0/24", "lab_left"])
        XCTAssertTrue(labPlan.commands[1].contains("--internal"))
        let router = try XCTUnwrap(labPlan.steps.first { $0.service == "router" }).arguments
        XCTAssertTrue(router.contains("lab_left,alias=router.lab") && router.contains("lab_right,alias=router.right.lab"))
        XCTAssertTrue(router.contains("sysctl.net.ipv4.ip_forward=1") && router.contains("NET_ADMIN"))
        XCTAssertEqual(Array(router.suffix(3)), ["alpine:3.21", "sleep", "infinity"])
        let server = try XCTUnwrap(labPlan.steps.first { $0.service == "server" }).arguments
        XCTAssertTrue(server.contains("lab_right,alias=server.lab,alias=web.lab"))

        // An edited env_file changes the hash; an image this up rebuilds recreates the container even with the same hash.
        let built = """
        name: b
        services:
          api:
            build: ./api
            env_file: [./api.env]
            stop_signal: SIGINT
          worker: {image: alpine:3.21, stop_grace_period: 1m}
        """
        let b = try ComposeLoader.load(text: built, file: "/b/compose.yaml", directory: "/b", projectName: nil, environment: [:], dotEnv: nil)
        let api = try XCTUnwrap(b.service("api"))
        let hashA = try ComposePlanner.runArguments(api, project: b, envFileText: { _ in "A=1\n" }).hash
        let hashB = try ComposePlanner.runArguments(api, project: b, envFileText: { _ in "A=2\n" }).hash
        XCTAssertTrue(hashA != hashB)
        var apiDetails = ContainerDetails()
        apiDetails.labels = [ComposeLabels.project: "b", ComposeLabels.service: "api", ComposeLabels.configHash: hashA]
        let apiState = ComposeState(containers: [ContainerRow(id: "b-api", name: "b-api", image: "b-api", state: "running", status: "",
                                                              ports: "", details: apiDetails)],
                                    networks: [NetworkRecord(name: "b_default", labels: [ComposeLabels.project: "b"])],
                                    images: [ImageRow(reference: "b-api:latest", repository: "b-api", tag: "latest", digest: "", size: "")])
        var only = ComposeUpOptions(); only.services = ["api"]
        let kept = try ComposePlanner.up(b, state: apiState, options: only, fileExists: { _ in (true, true) }, envFileText: { _ in "A=1\n" })
        XCTAssertTrue(kept.steps.isEmpty)
        only.build = true
        let rebuilt = try ComposePlanner.up(b, state: apiState, options: only, fileExists: { _ in (true, true) }, envFileText: { _ in "A=1\n" })
        XCTAssertEqual(rebuilt.steps.map(\.summary), ["Build b-api", "Recreate b-api (its image is rebuilt)", "Start b-api"])

        // stop: each service's grace period (10 s by default) and stop_signal, one command per distinct pair.
        XCTAssertEqual(ComposePlanner.stopCommands([("b-api", "api"), ("b-worker", "worker"), ("b-x", nil)], file: b, timeout: nil),
                       [["stop", "--time", "10", "--signal", "SIGINT", "b-api"], ["stop", "--time", "60", "b-worker"], ["stop", "--time", "10", "b-x"]])
        XCTAssertEqual(ComposePlanner.stopCommands([("b-worker", "worker"), ("b-x", nil)], file: nil, timeout: 3),
                       [["stop", "--time", "3", "b-worker", "b-x"]])
    }

    func testComposeImageChangesUnsetVariablesStatsRecordingTicksAndWeights() throws {
        // Unset variables read as empty strings and are named once, with where they are used; defaults and $$ aren't.
        let text = """
            services:
              web:
                image: "nginx:${TAG}"
                environment: ["A=$MISSING", "B=${MISSING}", "C=${OPT:-x}", "D=$$HOME", "E=${OPT+y}", "F=$SET"]
            """
        let loaded = try ComposeLoader.load(text: text, file: "/w/compose.yaml", directory: "/w", projectName: "w",
                                            environment: ["SET": "1"], dotEnv: "EMPTY=\n")
        let unset = loaded.warnings.filter { $0.contains("is not set") }
        XCTAssertEqual(unset.count, 2)
        XCTAssertTrue(unset[0].hasPrefix("TAG is not set") && unset[0].contains("services.web.image"))
        XCTAssertTrue(unset[1].hasPrefix("MISSING is not set") && unset[1].contains("services.web.environment[0], services.web.environment[1]"))
        XCTAssertEqual(loaded.service("web")?.image, "nginx:")
        var names: [String] = []
        XCTAssertEqual(try ComposeInterpolation.apply("${A:-$B}-$C", lookup: { $0 == "C" ? "c" : nil }, unset: { names.append($0) }), "-c")
        XCTAssertEqual(names, ["B"])

        // The image a container was created from is in its configuration.
        let json = #"[{"configuration":{"id":"w-web","image":{"reference":"docker.io/library/nginx:1.27","descriptor":{"digest":"sha256:old"}}},"status":{"state":"running"}}]"#
        XCTAssertEqual(try NativeParser.containers(json)[0].details?.imageDigest, "sha256:old")

        // A tag that names another image now recreates the container; the same image keeps it.
        let project = try ComposeLoader.load(text: "services:\n  web: {image: \"nginx:1.27\"}\n  db: {image: postgres:17, pull_policy: always}\n",
                                             file: "/w/compose.yaml", directory: "/w", projectName: "w", environment: [:], dotEnv: nil)
        func row(_ service: String, digest: String) throws -> ContainerRow {
            var details = ContainerDetails()
            let hash = try ComposePlanner.runArguments(try XCTUnwrap(project.service(service)), project: project).hash
            details.labels = [ComposeLabels.project: "w", ComposeLabels.service: service, ComposeLabels.configHash: hash]
            details.imageDigest = digest
            return ContainerRow(id: "w-\(service)", name: "w-\(service)", image: "", state: "running", status: "", ports: "", details: details)
        }
        func image(_ reference: String, _ digest: String) -> ImageRow {
            ImageRow(reference: reference, repository: "", tag: "", digest: digest, size: "")
        }
        let network = NetworkRecord(name: "w_default", labels: [ComposeLabels.project: "w"])
        let same = ComposeState(containers: [try row("web", digest: "sha256:a"), try row("db", digest: "sha256:p")], networks: [network],
                                images: [image("docker.io/library/nginx:1.27", "sha256:a"), image("docker.io/library/postgres:17", "sha256:p")])
        let kept = try ComposePlanner.up(project, state: same)
        XCTAssertEqual(kept.steps.map(\.summary), ["Pull postgres:17"])
        XCTAssertTrue(kept.notes.contains("w-web is up to date."))
        XCTAssertTrue(kept.notes.contains { $0.hasPrefix("w-db is up to date, unless the pull of postgres:17") })
        // After the pulls (`pulled`), the engine is read again: postgres moved, nginx didn't.
        var pulled = ComposeUpOptions(); pulled.pulled = true
        var moved = same; moved.images[1].digest = "sha256:new"
        let after = try ComposePlanner.up(project, state: moved, options: pulled)
        XCTAssertEqual(after.steps.map(\.summary), ["Recreate w-db (postgres:17 names another image now)", "Start w-db"])
        XCTAssertEqual(ComposeStackPlan.summarize(after, services: ["web", "db"]).changedServices, ["db"])
        var noRecreate = pulled; noRecreate.noRecreate = true
        XCTAssertTrue(try ComposePlanner.up(project, state: moved, options: noRecreate).steps.isEmpty)
        // An image `image list` doesn't show (or a container without a recorded digest) changes nothing.
        XCTAssertTrue(try ComposePlanner.up(project, state: ComposeState(containers: same.containers, networks: [network]), options: pulled).steps.isEmpty)

        // `arca stats --record`.
        let record = try StatsOptions.parse(["web", "db", "--record", "1s", "--for", "6h"])
        XCTAssertEqual(record.record, 1); XCTAssertEqual(record.watchFor, 21_600); XCTAssertEqual(record.containers, ["web", "db"])
        XCTAssertTrue(StatsOptions.wantsHistory(["web", "--record=2s"]))
        XCTAssertTrue(try StatsOptions.parse(["--record", "off"]).recordOff)
        XCTAssertEqual(try StatsOptions.parse(["web", "--record=5s"]).record, 5)
        XCTAssertThrowsError(try StatsOptions.parse(["web", "--record", "10s"]))
        XCTAssertThrowsError(try StatsOptions.parse(["web", "--record", "1.5s"]))
        // Too long for whole seconds and dates: refused, not a crash.
        for huge in ["inf", "1e30", "1e300d"] {
            XCTAssertNil(StatsQuery.parseDuration(huge))
            for flag in ["--record", "--since", "--every"] { XCTAssertThrowsError(try StatsOptions.parse(["web", flag, huge])) }
        }
        XCTAssertThrowsError(try StatsOptions.parse(["--record", "1s"]))
        XCTAssertThrowsError(try StatsOptions.parse(["web", "--record", "1s", "--for", "2d"]))
        XCTAssertThrowsError(try StatsOptions.parse(["web", "--record", "1s", "--since", "1h"]))
        XCTAssertThrowsError(try StatsOptions.parse(["web", "--for", "1h"]))
        XCTAssertThrowsError(try StatsOptions.parse(["--record", "off", "--for", "1h"]))
        let now = Date(timeIntervalSince1970: 1_766_300_000)
        let first = StatsRecordings.requests(["web"], interval: 1, duration: nil, now: now)
        XCTAssertEqual(first, [StatsRecording(containerID: "web", interval: 1, until: now.addingTimeInterval(3600))])
        let ended = StatsRecording(containerID: "old", interval: 2, until: now.addingTimeInterval(-1))
        var list = StatsRecordings.adding(first, to: [ended], now: now)
        XCTAssertEqual(list.map(\.containerID), ["web"])
        list = StatsRecordings.adding(StatsRecordings.requests(["db", "web"], interval: 5, duration: 60, now: now), to: list, now: now)
        XCTAssertEqual(StatsRecordings.intervals(list, now: now), ["db": 5, "web": 5])
        XCTAssertEqual(StatsRecordings.decode(StatsRecordings.encode(list)), list)
        XCTAssertEqual(StatsRecordings.decode("not json"), [])
        XCTAssertEqual(StatsRecordings.removing(["db"], from: list, now: now).map(\.containerID), ["web"])
        XCTAssertEqual(StatsRecordings.removing([], from: list, now: now), [])
        XCTAssertTrue(StatsRecordings.active(list, now: now.addingTimeInterval(61)).isEmpty)
        let ack = StatsRecordingAck(token: "t", problem: nil, recordings: list)
        XCTAssertEqual(StatsRecordings.decodeAck(StatsRecordings.encodeAck(ack)), ack)
        let due = StatsRecordings.due(["a": 1, "b": 5, "c": 2], lastSampled: ["a": now.addingTimeInterval(-0.95), "b": now.addingTimeInterval(-2)],
                                      now: now)
        XCTAssertEqual(due, ["a", "c"])
        // The main loop leaves a recorded container to the recording only while that has read it within the main interval.
        XCTAssertEqual(StatsRecordings.leftToRecording(["a": 1, "b": 5, "c": 2],
                                                       lastSampled: ["a": now.addingTimeInterval(-1), "b": now.addingTimeInterval(-30), "x": now],
                                                       now: now), ["a"])
        XCTAssertEqual(StatsRecordings.leftToRecording(["a": 1, "b": 5], lastSampled: ["a": now.addingTimeInterval(-3), "b": now.addingTimeInterval(-1)],
                                                       now: now, every: 2), ["b"])
        // Recordings at or above the interval set in Arca do nothing (Settings may have changed since).
        XCTAssertEqual(StatsRecordings.intervals(list, now: now, below: 5), [:])
        XCTAssertEqual(StatsRecordings.intervals(list, now: now, below: 6), ["db": 5, "web": 5])
        // 1 s ticks start just past whole seconds (one raw row per second); the 10 s work runs every tenth tick.
        XCTAssertTrue(abs(StatsHistory.nextTick(after: Date(timeIntervalSince1970: 100.73), interval: 1).timeIntervalSince1970 - 101.02) < 1e-6)
        XCTAssertTrue(abs(StatsHistory.nextTick(after: Date(timeIntervalSince1970: 100.01), interval: 10).timeIntervalSince1970 - 110.02) < 1e-6)
        XCTAssertTrue(StatsHistory.derivedDue(last: nil, now: now))
        XCTAssertFalse(StatsHistory.derivedDue(last: now.addingTimeInterval(-9), now: now))
        XCTAssertTrue(StatsHistory.derivedDue(last: now.addingTimeInterval(-9.95), now: now))
        // At the 10 s pace a batch that came back a little sooner than the last one still runs the derived work.
        XCTAssertTrue(StatsHistory.derivedDue(last: now.addingTimeInterval(-9.7), now: now, interval: 10))
        XCTAssertFalse(StatsHistory.derivedDue(last: now.addingTimeInterval(-4), now: now, interval: 10))
        // Below the 10 s pace the derived work waits for the first tick at or past 10 s (3 s ticks: 12 s, not 9 s).
        XCTAssertFalse(StatsHistory.derivedDue(last: now.addingTimeInterval(-9), now: now, interval: 3))
        XCTAssertTrue(StatsHistory.derivedDue(last: now.addingTimeInterval(-12), now: now, interval: 3))
        // 1 s only while the XPC read works, the history is on and something is sampled.
        XCTAssertEqual(StatsHistory.sampleInterval(usingCLI: false, retention: .sevenDays, sampling: true), 1)
        XCTAssertEqual(StatsHistory.sampleInterval(usingCLI: true, retention: .sevenDays, sampling: true), 10)
        XCTAssertEqual(StatsHistory.sampleInterval(usingCLI: false, retention: .off, sampling: true), 10)
        XCTAssertEqual(StatsHistory.sampleInterval(usingCLI: false, retention: .sevenDays, sampling: false), 10)
        // The 10 s batch sees the average CPU of the seconds in between.
        var window = StatsCPUWindow()
        func cpuRow(_ id: String, _ cpu: Double?) -> ContainerStats {
            let json = cpu.map { #"{"id":"\#(id)","cpuUtilization":\#($0)}"# } ?? #"{"id":"\#(id)"}"#
            return try! JSONDecoder().decode(ContainerStats.self, from: Data(json.utf8))
        }
        window.add([cpuRow("a", 0.2), cpuRow("b", nil)])
        window.add([cpuRow("a", 0.6)])
        let averaged = window.averaged([cpuRow("a", 0.6), cpuRow("b", nil), cpuRow("c", 0.3)])
        XCTAssertTrue(abs((averaged[0].cpuUtilization ?? 0) - 0.4) < 1e-9)
        XCTAssertNil(averaged[1].cpuUtilization)
        XCTAssertEqual(averaged[2].cpuUtilization, 0.3)
        XCTAssertEqual(window.averaged([cpuRow("a", 0.9)])[0].cpuUtilization, 0.9)
        // A recording's (or Live's) delta tracker takes .history's baseline when it has none or its own is from a
        // pause and older; while it reads on its own it keeps its baseline, so no stretch of time drops out.
        var recordTracker = XPCStatsDeltaTracker()
        let old = XPCStatsDeltaTracker.Baseline(cpuUsageUsec: 1_000, timestamp: now.addingTimeInterval(-100))
        let fresh = XPCStatsDeltaTracker.Baseline(cpuUsageUsec: 50_000, timestamp: now.addingTimeInterval(-5))
        recordTracker.adoptNewer(old, for: "a", now: now)
        XCTAssertEqual(recordTracker.baselines["a"]?.cpuUsageUsec, 1_000)
        recordTracker.adoptNewer(fresh, for: "a", now: now)
        XCTAssertEqual(recordTracker.baselines["a"]?.cpuUsageUsec, 50_000)
        recordTracker.adoptNewer(old, for: "a", now: now)
        XCTAssertEqual(recordTracker.baselines["a"]?.cpuUsageUsec, 50_000)
        let ownRecent = XPCStatsDeltaTracker.Baseline(cpuUsageUsec: 60_000, timestamp: now.addingTimeInterval(-1))
        let historyNewer = XPCStatsDeltaTracker.Baseline(cpuUsageUsec: 70_000, timestamp: now.addingTimeInterval(-0.4))
        recordTracker.seedBaseline(for: "b", baseline: ownRecent)
        recordTracker.adoptNewer(historyNewer, for: "b", now: now)
        XCTAssertEqual(recordTracker.baselines["b"]?.cpuUsageUsec, 60_000)
        XCTAssertTrue(XPCStatsDeltaTracker.borrowing(.record) && XPCStatsDeltaTracker.borrowing(.live) && !XPCStatsDeltaTracker.borrowing(.history))

        // Raw rows cover the time to the next sample, and averages weigh them by it: twenty 1-second samples of 100 %
        // and two 10-second ones of 0 % average 50 %, not 91 %.
        func sample(_ t: TimeInterval, cpu: Double) -> StatsSample {
            StatsSample(containerID: "web", timestamp: now.addingTimeInterval(t), cpuPercent: cpu, memoryUsageBytes: 1 << 20)
        }
        let rows = StatsRow.rows(fromRaw: [sample(-20, cpu: 0), sample(-10, cpu: 0)] + (0..<20).map { sample(Double($0), cpu: 100) })
        XCTAssertEqual(rows.map(\.seconds), [10, 10] + Array(repeating: 1, count: 20))
        XCTAssertEqual(rows.map(\.covered).reduce(0, +), 40)
        let merged = StatsQuery.aggregate(rows, every: 3600, timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].cpuAvg, 50); XCTAssertEqual(merged[0].samples, 22); XCTAssertEqual(merged[0].covered, 40)
        XCTAssertEqual(StatsSummary.make(containerID: "web", rows: rows, fields: [.cpu]).lines.first?.avg, 50)
        // Buckets: samples × 10 s, at most the bucket.
        XCTAssertEqual(StatsRow(start: now, seconds: 60, samples: 60, tier: .minute).covered, 60)
        XCTAssertEqual(StatsRow(start: now, seconds: 60, samples: 3, tier: .minute).covered, 30)
        XCTAssertEqual(StatsQuery.autoEvery(window: 120, finest: .raw, finestSeconds: 1), 1)
        XCTAssertEqual(StatsQuery.autoEvery(window: 120, finest: .raw), 1)
        // Only 10 s history (from before 1 s sampling) in the window: no rows finer than that.
        XCTAssertEqual(StatsQuery.autoEvery(window: 120, finest: .raw, finestSeconds: 10), 10)
        XCTAssertEqual(StatsQuery.autoEvery(window: 3_600, finest: .raw, finestSeconds: 1), 60)

        // The Run forms' suggestion note.
        let advice = try XCTUnwrap(MemoryAdvice.resolve(peakBytes: 600 << 20, window: 7 * 86_400))
        XCTAssertEqual(advice.memory, "768m")
        XCTAssertTrue(advice.formNote(name: "web").hasPrefix("Use 768m: web peaked at"))
        XCTAssertTrue(try XCTUnwrap(MemoryAdvice.resolve(peakBytes: 950 << 20, limitBytes: 1 << 30)).formNote(name: "web").hasPrefix("Use 1g, the limit"))
    }

    func testComposeStacksLayoutPlanHealthAndLogs() throws {
        let shop = """
        name: shop
        services:
          web:
            image: nginx:1.27
            ports: ["8080:80"]
            networks: [front]
            depends_on: [api]
          api:
            image: shop/api:dev
            networks: [front, back]
            depends_on:
              db: {condition: service_healthy}
              cache: {condition: service_started}
          worker:
            image: shop/api:dev
            networks: [back]
            depends_on: [api]
          db:
            image: postgres:17
            networks: [back]
            healthcheck: {test: ["CMD-SHELL", "pg_isready"], interval: 5s, retries: 3}
          cache:
            image: redis:7
            networks: [back]
        networks:
          front:
          back:
        """
        let file = "/w/shop/compose.yaml"
        let project = try ComposeLoader.load(text: shop, file: file, directory: "/w/shop", projectName: nil, environment: [:], dotEnv: nil)
        func hash(_ service: String) throws -> String {
            try ComposePlanner.runArguments(try XCTUnwrap(project.service(service)), project: project, envFileText: { _ in nil }).hash
        }
        func row(_ service: String, running: Bool, hash: String, networks: [String], project name: String = "shop",
                 file path: String = "/w/shop/compose.yaml") -> ContainerRow {
            var details = ContainerDetails()
            details.labels = [ComposeLabels.project: name, ComposeLabels.service: service, ComposeLabels.configHash: hash,
                              ComposeLabels.file: path]
            details.networks = networks.map { ContainerDetails.Network(name: $0) }
            return ContainerRow(id: "\(name)-\(service)", name: "\(name)-\(service)", image: "", state: running ? "running" : "stopped",
                                status: "", ports: "", details: details)
        }
        let rows = [row("db", running: true, hash: try hash("db"), networks: ["shop_back"]),
                    row("cache", running: true, hash: try hash("cache"), networks: ["shop_back"]),
                    row("api", running: true, hash: "old", networks: ["shop_front", "shop_back"]),
                    row("worker", running: false, hash: try hash("worker"), networks: ["shop_back"]),
                    row("web", running: true, hash: try hash("web"), networks: ["shop_front"]),
                    ContainerRow(id: "plain", name: "plain", image: "", state: "running", status: "", ports: "")]
        let networks = [NetworkRecord(name: "shop_front", subnet: "192.168.70.0/24", labels: [ComposeLabels.project: "shop", ComposeLabels.network: "front"]),
                        NetworkRecord(name: "shop_back", subnet: "192.168.71.0/24", labels: [ComposeLabels.project: "shop", ComposeLabels.network: "back"]),
                        NetworkRecord(name: "default", subnet: "192.168.64.0/24", isBuiltin: true)]
        let blog = try ComposeLoader.load(text: "services:\n  app: {image: ghost:5}\n", file: "/w/blog/compose.yaml", directory: "/w/blog",
                                          projectName: nil, environment: [:], dotEnv: nil)
        let files: [String: ComposeFileRead] = [file: .loaded(project), "/w/blog/compose.yaml": .loaded(blog)]
        let stacks = ComposeStacks.build(containers: rows, networks: networks, files: files,
                                         remembered: ["/w/blog/compose.yaml", file, "/w/gone.yaml"])
        XCTAssertEqual(stacks.map(\.name), ["blog", "shop"])
        XCTAssertTrue(stacks[0].isDown)
        XCTAssertEqual(stacks[0].services.map(\.name), ["app"])
        let stack = stacks[1]
        XCTAssertEqual(stack.file, file)
        XCTAssertNil(stack.fileProblem)
        XCTAssertEqual(stack.runningCount, 4)
        XCTAssertEqual(stack.service("api")?.networks, ["shop_front", "shop_back"])
        XCTAssertEqual(stack.service("db")?.hasHealthcheck, true)
        XCTAssertEqual(stack.service(containerID: "shop-web")?.name, "web")
        XCTAssertEqual(stack.networks.map(\.key), ["front", "back"])
        XCTAssertEqual(stack.networks.first?.subnet, "192.168.70.0/24")
        XCTAssertEqual(Array(stack.services.map(\.name).prefix(2)).sorted(), ["cache", "db"])
        XCTAssertEqual(ComposeStacks.ownedNetworkNames(networks), ["shop_front", "shop_back"])

        // Layout: stages by depends_on depth, a band per network set with api's two networks between front and back.
        let layout = ComposeStackLayout.compute(stack)
        XCTAssertEqual(layout.stageTitles, ["1 · start", "2 · after db healthy, cache", "3 · after api"])
        XCTAssertEqual(layout.bands.map(\.title), ["front", "front + back", "back"])
        XCTAssertEqual(layout.bands.map(\.detail), ["192.168.70.0/24", "on 2 networks", "192.168.71.0/24"])
        XCTAssertEqual(layout.bands.map(\.rowCount), [1, 1, 2])
        XCTAssertEqual(layout.rowCount, 4)
        XCTAssertEqual(layout.node("web").map { [$0.stage, $0.row] }, [2, 0])
        XCTAssertEqual(layout.node("api").map { [$0.stage, $0.row] }, [1, 1])
        XCTAssertEqual(layout.node("worker").map { [$0.stage, $0.row] }, [2, 2])
        XCTAssertEqual(Set([layout.node("db")!.row, layout.node("cache")!.row]), [2, 3])
        XCTAssertEqual(layout.edges.count, 4)
        XCTAssertTrue(layout.edges.contains { $0.from == "db" && $0.to == "api" && $0.condition == .healthy })

        // Up plan per service: api's hash changed, worker is stopped, the rest is kept.
        let state = ComposeState(containers: rows, networks: networks)
        let plan = try XCTUnwrap(ComposeStackPlan.compute(stack, state: state, presets: SizePreset.builtIn))
        XCTAssertNil(plan.problem)
        XCTAssertEqual(plan.changedServices, ["api"])
        XCTAssertEqual(plan.items.first { $0.service == "api" }?.reason, "its configuration changed")
        XCTAssertEqual(plan.items.first { $0.service == "worker" }?.action, .start)
        XCTAssertEqual(plan.items.filter { $0.action == .keep }.map(\.service).sorted(), ["cache", "db", "web"])
        XCTAssertEqual(plan.items.map(\.service), stack.services.map(\.name))
        XCTAssertTrue(plan.resources.isEmpty)
        XCTAssertFalse(plan.isUpToDate)
        XCTAssertTrue(plan.notes.isEmpty)
        // The down stack: everything is created.
        let fresh = try XCTUnwrap(ComposeStackPlan.compute(stacks[0], state: state, presets: SizePreset.builtIn))
        XCTAssertEqual(fresh.items.map(\.action), [.create])
        XCTAssertEqual(fresh.resources, ["network blog_default"])
        // A planner refusal is the plan's problem.
        let taken = ComposeState(containers: [ContainerRow(id: "blog-app", name: "blog-app", image: "", state: "running", status: "", ports: "")])
        XCTAssertNotNil(ComposeStackPlan.compute(stacks[0], state: taken, presets: SizePreset.builtIn)?.problem)
        // A one-shot dependency that runs again isn't a change.
        let oneShot = try ComposeLoader.load(text: "services:\n  m: {image: x}\n  a: {image: x, depends_on: {m: {condition: service_completed_successfully}}}\n",
                                             file: "/p/c.yaml", directory: "/p", projectName: "p", environment: [:], dotEnv: nil)
        let oneShotRows = try ["m", "a"].map { name -> ContainerRow in
            let hash = try ComposePlanner.runArguments(try XCTUnwrap(oneShot.service(name)), project: oneShot, detach: name != "m",
                                                       envFileText: { _ in nil }).hash
            return row(name, running: name == "a", hash: hash, networks: ["p_default"], project: "p", file: "/p/c.yaml")
        }
        let oneShotStack = try XCTUnwrap(ComposeStacks.build(containers: oneShotRows, networks: [], files: ["/p/c.yaml": .loaded(oneShot)],
                                                             remembered: []).first)
        let rerun = try XCTUnwrap(ComposeStackPlan.compute(oneShotStack, state: ComposeState(containers: oneShotRows,
            networks: [NetworkRecord(name: "p_default", labels: [ComposeLabels.project: "p"])]), presets: SizePreset.builtIn))
        XCTAssertEqual(rerun.items.map { $0.action }, [ComposeStackPlan.Action.rerun, .keep])
        XCTAssertTrue(rerun.isUpToDate)

        // Without a usable file the stack still shows from its labels and the containers' networks.
        let broken = ComposeStacks.build(containers: [row("a", running: true, hash: "h", networks: ["x_default"], project: "x", file: "/w/x.yaml")],
                                         networks: [NetworkRecord(name: "x_default", labels: [ComposeLabels.project: "x", ComposeLabels.network: "default"])],
                                         files: ["/w/x.yaml": .failed("x.yaml: bad")], remembered: [])
        XCTAssertEqual(broken.first?.fileProblem, "x.yaml: bad")
        XCTAssertEqual(broken.first?.services.map(\.name), ["a"])
        XCTAssertEqual(broken.first?.networks.map(\.key), ["default"])
        XCTAssertNil(ComposeStackPlan.compute(try XCTUnwrap(broken.first), state: state, presets: SizePreset.builtIn))
        // A file that now names another project doesn't describe the stack.
        let renamed = ComposeStacks.build(containers: [row("app", running: true, hash: "h", networks: [], project: "old", file: "/w/blog/compose.yaml")],
                                          networks: [], files: files, remembered: [])
        XCTAssertNil(renamed.first { $0.name == "old" }?.project)
        XCTAssertNotNil(renamed.first { $0.name == "old" }?.fileProblem)
        // A file read under `-p` keeps its own name apart, and a remembered file read under it shows as that stack.
        XCTAssertEqual(blog.ownName, "blog")
        let custom = try ComposeLoader.load(text: "services:\n  app: {image: ghost:5}\n", file: "/w/blog/compose.yaml", directory: "/w/blog",
                                            projectName: "Custom", environment: [:], dotEnv: nil)
        XCTAssertEqual([custom.name, custom.ownName], ["custom", "blog"])
        let downCustom = ComposeStacks.build(containers: [], networks: [], files: ["/w/blog/compose.yaml": .loaded(custom)],
                                             remembered: ["/w/blog/compose.yaml"])
        XCTAssertEqual(downCustom.map(\.name), ["custom"])
        XCTAssertEqual(downCustom.first?.isDown, true)
        // The Up plan hashes the env files' text it is given, so an edited env file means a recreate.
        let withEnv = try ComposeLoader.load(text: "services:\n  app: {image: x, env_file: app.env}\n", file: "/e/compose.yaml",
                                             directory: "/e", projectName: nil, environment: [:], dotEnv: nil)
        XCTAssertEqual(withEnv.service("app")?.envFiles, ["/e/app.env"])
        let envHash = try ComposePlanner.runArguments(try XCTUnwrap(withEnv.service("app")), project: withEnv,
                                                      envFileText: { _ in "A=1\n" }).hash
        let envRows = [row("app", running: true, hash: envHash, networks: ["e_default"], project: "e", file: "/e/compose.yaml")]
        let envStack = try XCTUnwrap(ComposeStacks.build(containers: envRows, networks: [], files: ["/e/compose.yaml": .loaded(withEnv)],
                                                         remembered: []).first)
        let envState = ComposeState(containers: envRows, networks: [NetworkRecord(name: "e_default", labels: [ComposeLabels.project: "e"])])
        let sameEnv = try XCTUnwrap(ComposeStackPlan.compute(envStack, state: envState, presets: SizePreset.builtIn,
                                                             envFileText: { $0 == "/e/app.env" ? "A=1\n" : nil }))
        XCTAssertTrue(sameEnv.isUpToDate)
        let editedEnv = try XCTUnwrap(ComposeStackPlan.compute(envStack, state: envState, presets: SizePreset.builtIn,
                                                               envFileText: { $0 == "/e/app.env" ? "A=2\n" : nil }))
        XCTAssertEqual(editedEnv.changedServices, ["app"])
        // A stack is a Switchboard resource: traced to its services and networks, closed when it's no longer listed.
        let trace = SwitchboardTrace.compute(origin: .stack("shop"), containers: rows, networks: networks, volumes: [], images: [],
                                             clusters: [], machines: [], builder: nil, dnsDomains: [], registries: [])
        XCTAssertEqual(trace.relations[.container("shop-api")], "service api")
        XCTAssertEqual(trace.relations[.network("shop_back")], "network")
        XCTAssertNil(trace.relations[.container("plain")])
        XCTAssertEqual(SwitchboardTrace.compute(origin: .container("shop-db"), containers: rows, networks: networks, volumes: [], images: [],
                                                clusters: [], machines: [], builder: nil, dnsDomains: [], registries: []).relations[.stack("shop")], "stack shop")
        XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: .stats, for: .stack("shop")), .overview)
        XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: .logsExec, for: .stack("shop")), .logsExec)
        XCTAssertEqual(SwitchboardInventory(stacks: ["shop"]).contains(.stack("blog")), false)
        XCTAssertNil(SwitchboardInventory().contains(.stack("blog")))
        XCTAssertEqual(SwitchboardInventory(stacks: ["a"]).merging(SwitchboardInventory(containers: [])).stacks, ["a"])
        XCTAssertEqual(ComposeRecents.adding("/b", to: ["/a", "/b", "/c"]), ["/b", "/a", "/c"])
        XCTAssertEqual(ComposeRecents.adding("/n", to: (0..<20).map { "/\($0)" }).count, ComposeRecents.limit)

        // Health from Arca's own probes.
        XCTAssertEqual(ComposeHealth.next(passed: true, failures: 0, retries: 3, sinceStart: 1, startPeriod: 0, previous: nil), .healthy)
        XCTAssertEqual(ComposeHealth.next(passed: false, failures: 5, retries: 3, sinceStart: 5, startPeriod: 30, previous: nil), .starting)
        XCTAssertEqual(ComposeHealth.next(passed: false, failures: 1, retries: 3, sinceStart: 60, startPeriod: 30, previous: .healthy), .healthy)
        XCTAssertEqual(ComposeHealth.next(passed: false, failures: 3, retries: 3, sinceStart: 60, startPeriod: 30, previous: .healthy), .unhealthy)
        // Docker's start period: failures before the first pass don't count; after a pass, or once it is over, they do.
        XCTAssertFalse(ComposeHealth.countsFailure(sinceStart: 5, startPeriod: 30, previous: nil))
        XCTAssertFalse(ComposeHealth.countsFailure(sinceStart: 5, startPeriod: 30, previous: .starting))
        XCTAssertTrue(ComposeHealth.countsFailure(sinceStart: 5, startPeriod: 30, previous: .healthy))
        XCTAssertTrue(ComposeHealth.countsFailure(sinceStart: 31, startPeriod: 30, previous: nil))
        XCTAssertTrue(ComposeHealth.countsFailure(sinceStart: nil, startPeriod: 30, previous: nil))
        let check = try XCTUnwrap(project.service("db")?.healthcheck)
        XCTAssertEqual(ComposeHealth.probeInterval(check), 10)

        // Merged logs: timed lines interleave, untimed lines follow their predecessor.
        let merged = ComposeStackLogs.merge([
            (service: "db", text: "2026-12-20T18:04:31.500Z ready\ncontinued\n2026-12-20T18:04:33Z checkpoint"),
            (service: "api", text: "2026-12-20T18:04:32+00:00 listening\n"),
            (service: "web", text: "no time here")])
        XCTAssertEqual(merged.map(\.service), ["db", "db", "api", "db", "web"])
        XCTAssertEqual(merged.map(\.id), [0, 1, 2, 3, 4])
        XCTAssertNotNil(ComposeStackLogs.timestamp("2026-12-20 18:04:31 x"))
        XCTAssertNil(ComposeStackLogs.timestamp("LOG: 2026-12-20"))
    }

    func testComposeCommandLine() throws {
        let defaults = CLIDefaults()
        func route(_ args: [String]) throws -> ArcaCLI.Invocation { try ArcaCLI.route(args, defaults: defaults, environment: [:]) }
        guard case .compose(let up) = try route(["up", "-d", "--build", "web"]).route else { return XCTFail("up") }
        XCTAssertEqual(up.verb, .up); XCTAssertTrue(up.detach && up.up.build); XCTAssertEqual(up.up.services, ["web"])
        let dry = try route(["up", "-n"])
        XCTAssertTrue(dry.globals.dryRun)
        guard case .compose(let down) = try route(["down", "-v", "-t", "3"]).route else { return XCTFail("down") }
        XCTAssertEqual(down.down, .init(volumes: true, timeout: 3))
        XCTAssertThrowsError(try route(["down", "web"]))
        guard case .compose(let exec) = try route(["compose", "-p", "demo", "-f", "c.yml", "exec", "-T", "-e", "A=1", "web", "ls", "-h"]).route else {
            return XCTFail("exec")
        }
        XCTAssertEqual(exec.projectName, "demo"); XCTAssertEqual(exec.file, "c.yml"); XCTAssertTrue(exec.noTTY)
        XCTAssertEqual(exec.execFlags, ["-e", "A=1"]); XCTAssertEqual(exec.services, ["web"]); XCTAssertEqual(exec.command, ["ls", "-h"])
        guard case .compose(let logs) = try route(["compose", "logs", "-f", "-n", "50", "web", "db"]).route else { return XCTFail("logs") }
        XCTAssertTrue(logs.follow); XCTAssertEqual(logs.tail, "50"); XCTAssertEqual(logs.services, ["web", "db"])
        guard case .compose(let ps) = try route(["compose", "ps", "--format", "json"]).route else { return XCTFail("ps") }
        XCTAssertEqual(ps.listArguments, ["--format", "json"])
        XCTAssertEqual(try route(["compose"]).route, .text(ComposeCommand.usage))
        XCTAssertEqual(try route(["up", "--help"]).route, .text(ComposeCommand.usage))
        XCTAssertThrowsError(try route(["compose", "frobnicate"]))
        XCTAssertThrowsError(try route(["compose", "exec", "web"]))
        XCTAssertThrowsError(try route(["up", "--build", "--no-build"]))
        XCTAssertThrowsError(try route(["compose", "ps", "a", "b"]))
    }

    func testImageSlimPlan() throws {
        // `image list --format json` (1.8.0): per-platform variants, attestation manifests as unknown/unknown.
        let json = """
        [{"id":"aaa","configuration":{"name":"docker.io/library/rust:1.90","creationDate":"2026-11-01T00:00:00Z",
          "descriptor":{"digest":"sha256:aaa","mediaType":"application/vnd.oci.image.index.v1+json","size":9000}},
          "variants":[
            {"platform":{"os":"linux","architecture":"amd64"},"digest":"sha256:m-amd64","size":600000000,"config":{}},
            {"platform":{"os":"linux","architecture":"arm64","variant":"v8"},"digest":"sha256:m-arm64","size":500000000,"config":{}},
            {"platform":{"os":"linux","architecture":"ppc64le"},"digest":"sha256:m-ppc","size":550000000,"config":{}},
            {"platform":{"os":"unknown","architecture":"unknown"},"digest":"sha256:att","size":1000,"config":{}}]},
         {"id":"aaa","configuration":{"name":"docker.io/library/rust:latest","creationDate":"2026-11-01T00:00:00Z",
          "descriptor":{"digest":"sha256:aaa","mediaType":"application/vnd.oci.image.index.v1+json","size":9000}},
          "variants":[
            {"platform":{"os":"linux","architecture":"amd64"},"digest":"sha256:m-amd64","size":600000000,"config":{}},
            {"platform":{"os":"linux","architecture":"arm64","variant":"v8"},"digest":"sha256:m-arm64","size":500000000,"config":{}},
            {"platform":{"os":"linux","architecture":"ppc64le"},"digest":"sha256:m-ppc","size":550000000,"config":{}}]},
         {"id":"bbb","configuration":{"name":"docker.io/library/alpine:3","creationDate":"2026-11-01T00:00:00Z",
          "descriptor":{"digest":"sha256:bbb","mediaType":"application/vnd.oci.image.index.v1+json","size":900}},
          "variants":[{"platform":{"os":"linux","architecture":"arm64","variant":"v8"},"digest":"sha256:a-arm64","size":4000000,"config":{}}]},
         {"id":"ccc","configuration":{"name":"docker.io/library/nginx:1.29","creationDate":"2026-11-01T00:00:00Z",
          "descriptor":{"digest":"sha256:ccc","mediaType":"application/vnd.oci.image.index.v1+json","size":900}},
          "variants":[
            {"platform":{"os":"linux","architecture":"amd64"},"digest":"sha256:n-amd64","size":70000000,"config":{}},
            {"platform":{"os":"linux","architecture":"arm64","variant":"v8"},"digest":"sha256:n-arm64","size":68000000,"config":{}}]},
         {"id":"ddd","configuration":{"name":"docker.io/library/redis@sha256:ddd","creationDate":"2026-11-01T00:00:00Z",
          "descriptor":{"digest":"sha256:ddd","mediaType":"application/vnd.oci.image.index.v1+json","size":900}},
          "variants":[
            {"platform":{"os":"linux","architecture":"amd64"},"digest":"sha256:r-amd64","size":50000000,"config":{}},
            {"platform":{"os":"linux","architecture":"arm64","variant":"v8"},"digest":"sha256:r-arm64","size":48000000,"config":{}}]},
         {"id":"eee","configuration":{"name":"docker.io/library/legacy:1","creationDate":"2026-11-01T00:00:00Z",
          "descriptor":{"digest":"sha256:eee","mediaType":"application/vnd.oci.image.index.v1+json","size":900}},
          "variants":[
            {"platform":{"os":"linux","architecture":"amd64"},"digest":"sha256:l-amd64","size":30000000,"config":{}},
            {"platform":{"os":"linux","architecture":"386"},"digest":"sha256:l-386","size":30000000,"config":{}}]}]
        """
        let images = try NativeParser.images(json)
        XCTAssertEqual(images[0].variants.map(\.platform), ["linux/amd64", "linux/arm64/v8", "linux/ppc64le"])
        XCTAssertEqual(images[0].sizeBytes, 1_650_000_000)
        XCTAssertTrue(images[0].variants[1].matches("linux/arm64"))
        XCTAssertTrue(images[0].variants[1].matches("linux/aarch64/v8"))
        XCTAssertFalse(images[0].variants[0].matches("linux/arm64"))
        XCTAssertTrue(images[4].isDangling)

        var amd = ContainerDetails(); amd.platform = "linux/amd64"
        var arm = ContainerDetails(); arm.platform = "linux/arm64"
        let containers = [
            ContainerRow(id: "web", name: "web", image: "nginx:1.29", state: "running", status: "", ports: "", details: amd),
            ContainerRow(id: "build", name: "build", image: "rust:1.90", state: "stopped", status: "", ports: "", details: arm),
        ]
        let snapshots = ["m-amd64": Int64(2_000_000_000), "m-ppc": 0]

        // --all: only multi-platform tagged images. rust's two tags go together; nginx runs on amd64, so it is skipped
        // with a hint; legacy has no arm64.
        let all = ImageSlimPlan.make(images: images, containers: containers, options: try ImageSlimOptions.parse(["--all"]),
                                     hostArchitecture: "arm64", snapshotBytes: { snapshots[$0] })
        XCTAssertEqual(all.entries.count, 1)
        let rust = all.entries[0]
        XCTAssertEqual(rust.references, ["docker.io/library/rust:1.90", "docker.io/library/rust:latest"])
        XCTAssertEqual(rust.keep.platform, "linux/arm64/v8")
        XCTAssertEqual(rust.dropped.map(\.platform), ["linux/amd64", "linux/ppc64le"])
        XCTAssertEqual(rust.droppedBytes, 1_150_000_000 + 2_000_000_000)
        XCTAssertEqual(rust.users, ["build"])
        XCTAssertEqual(all.skipped.map(\.reference), ["docker.io/library/nginx:1.29", "docker.io/library/legacy:1"])
        XCTAssertTrue(all.skipped[0].reason.contains("--platform linux/amd64 keeps that one"))
        XCTAssertTrue(all.skipped[1].reason.contains("has no linux/arm64 content"))
        XCTAssertEqual(all.danglingAlsoPruned, ["docker.io/library/redis@sha256:ddd"])
        XCTAssertEqual(all.peakExtraBytes, 1_000_000_000)
        // Save the kept platform, load it back in place, then one prune; never image delete or prune --all.
        XCTAssertEqual(all.commands { "/tmp/s/image-\($0).tar" }, [
            ["image", "save", "--platform", "linux/arm64/v8", "--output", "/tmp/s/image-0.tar",
             "docker.io/library/rust:1.90", "docker.io/library/rust:latest"],
            ["image", "load", "--input", "/tmp/s/image-0.tar"],
            ["image", "prune"],
        ])
        let report = all.report()
        XCTAssertTrue(report.contains("keeps linux/arm64/v8"))
        XCTAssertTrue(report.contains("drops 2 platforms"))
        XCTAssertTrue(report.contains("also deletes 1 untagged image"))
        XCTAssertTrue(report.contains("Tags stay; digests change."))
        XCTAssertTrue(report.contains("used by build on linux/arm64/v8, which is kept"))
        XCTAssertFalse(all.hasMissing)
        var partial = all
        partial.unlistedNote = "1 image could not be read and is not listed."
        XCTAssertTrue(partial.report().contains("is not listed. If any of them is untagged, container image prune deletes it too."))

        // Named images: short names match, the other tag joins, unknown sizes stay unknown.
        let named = ImageSlimPlan.make(images: images, containers: [], options: try ImageSlimOptions.parse(["rust:latest", "alpine:3", "nope:1", "redis@sha256:ddd"]),
                                       hostArchitecture: "arm64")
        XCTAssertEqual(named.entries.map(\.alsoTagged), [["docker.io/library/rust:1.90"]])
        XCTAssertNil(named.entries[0].droppedSnapshotBytes)
        XCTAssertEqual(named.entries[0].droppedBytes, 1_150_000_000)
        XCTAssertEqual(named.skipped.map { String($0.reason.prefix(14)) }, ["no such image", "already only l", "untagged; cont"])
        XCTAssertTrue(named.hasMissing)
        // Keeping amd64 for nginx works, since its container runs on amd64.
        let nginx = ImageSlimPlan.make(images: images, containers: containers,
                                       options: try ImageSlimOptions.parse(["nginx:1.29", "--platform", "linux/amd64"]), hostArchitecture: "arm64")
        XCTAssertEqual(nginx.entries.first?.keep.platform, "linux/amd64")
        XCTAssertEqual(nginx.entries.first?.dropped.map(\.platform), ["linux/arm64/v8"])
        // A cluster sharing the image store stops everything.
        let held = ImageSlimPlan.make(images: images, containers: [], options: try ImageSlimOptions.parse(["--all"]), hostArchitecture: "arm64",
                                      imageHold: PrunePlan.imageHold(clusters: nil))
        XCTAssertTrue(held.isEmpty)
        XCTAssertTrue(held.report().hasPrefix("Nothing slimmed"))
        XCTAssertEqual(held.commands { _ in "x" }, [])
        // Not enough room for the largest image's archive and its load.
        XCTAssertNotNil(all.spaceProblem(availableBytes: 1_200_000_000))
        XCTAssertNil(all.spaceProblem(availableBytes: 20_000_000_000))
        XCTAssertNil(all.spaceProblem(availableBytes: nil))

        // Two indexes listing the same amd64 manifest (tags pushed separately): slimming one frees nothing of that
        // platform, since the other index keeps its blobs and snapshot; slimming both frees it once.
        let shared = [
            ImageRow(reference: "docker.io/library/py:3.12", repository: "docker.io/library/py", tag: "3.12", digest: "sha256:i1", size: "",
                     variants: [ImageVariant(platform: "linux/arm64/v8", digest: "sha256:p-arm", size: 100),
                                ImageVariant(platform: "linux/amd64", digest: "sha256:p-amd", size: 1000),
                                ImageVariant(platform: "linux/s390x", digest: "sha256:p-s390", size: 10)]),
            ImageRow(reference: "docker.io/library/py:3.12-slim", repository: "docker.io/library/py", tag: "3.12-slim", digest: "sha256:i2", size: "",
                     variants: [ImageVariant(platform: "linux/arm64/v8", digest: "sha256:p-arm", size: 100),
                                ImageVariant(platform: "linux/amd64", digest: "sha256:p-amd", size: 1000)]),
        ]
        let sizes = ["p-amd": Int64(5000), "p-s390": 50]
        let one = ImageSlimPlan.make(images: shared, containers: [], options: try ImageSlimOptions.parse(["py:3.12"]),
                                     hostArchitecture: "arm64", snapshotBytes: { sizes[$0] })
        XCTAssertEqual(one.entries.first?.retained.map(\.platform), ["linux/amd64"])
        XCTAssertEqual(one.entries.first?.droppedBytes, 10 + 50)
        XCTAssertTrue(one.report().contains("linux/amd64 stays in the store: another image lists the same content"))
        let both = ImageSlimPlan.make(images: shared, containers: [], options: try ImageSlimOptions.parse(["--all"]),
                                      hostArchitecture: "arm64", snapshotBytes: { sizes[$0] })
        XCTAssertEqual(both.entries.map(\.droppedBytes), [Int64(1000 + 5000 + 10 + 50), 0])
        XCTAssertEqual(both.totalBytes, 6060)
        XCTAssertTrue(both.entries.allSatisfy { $0.retained.isEmpty })

        // Options and routing.
        XCTAssertThrowsError(try ImageSlimOptions.parse([]))
        XCTAssertThrowsError(try ImageSlimOptions.parse(["--all", "rust"]))
        XCTAssertThrowsError(try ImageSlimOptions.parse(["rust", "--platform", "arm64"]))
        XCTAssertThrowsError(try ImageSlimOptions.parse(["rust", "--bogus"]))
        XCTAssertEqual(try ImageSlimOptions.parse(["--platform=linux/amd64", "-f", "rust"]),
                       ImageSlimOptions(references: ["rust"], platform: "linux/amd64", force: true))
        let defaults = CLIDefaults()
        let routed = try ArcaCLI.route(["image", "slim", "-n", "rust"], defaults: defaults, environment: [:])
        XCTAssertEqual(routed.route, .imageSlim(ImageSlimOptions(references: ["rust"])))
        XCTAssertTrue(routed.globals.dryRun)
        XCTAssertEqual(try ArcaCLI.route(["i", "slim", "--all"], defaults: defaults, environment: [:]).route, .imageSlim(ImageSlimOptions(all: true)))
        // CONTAINER_DEFAULT_PLATFORM is what `container run` picks, so it is the default kept platform; --platform wins.
        XCTAssertEqual(try ArcaCLI.route(["image", "slim", "--all"], defaults: defaults, environment: ["CONTAINER_DEFAULT_PLATFORM": "linux/amd64"]).route,
                       .imageSlim(ImageSlimOptions(all: true, platform: "linux/amd64")))
        XCTAssertEqual(try ArcaCLI.route(["image", "slim", "--all", "--platform", "linux/arm64"], defaults: defaults,
                                         environment: ["CONTAINER_DEFAULT_PLATFORM": "linux/amd64"]).route,
                       .imageSlim(ImageSlimOptions(all: true, platform: "linux/arm64")))
        XCTAssertEqual(try ArcaCLI.route(["image", "slim", "--help"], defaults: defaults, environment: [:]).route, .text(ImageSlimOptions.usage))
        XCTAssertEqual(try ArcaCLI.route(["image", "ls"], defaults: defaults, environment: [:]).route, .container(["image", "ls"]))

        // Snapshot sizes: unknown without a snapshots folder, zero for a platform never unpacked.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("arca-slim-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertNil(ImageSnapshotSizes.bytes(appRoot: root.path, digestHex: "abc"))
        let folder = root.appendingPathComponent("snapshots/abc")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(count: 64 * 1024).write(to: folder.appendingPathComponent("snapshot"))
        XCTAssertTrue((ImageSnapshotSizes.bytes(appRoot: root.path, digestHex: "abc") ?? 0) >= 64 * 1024)
        XCTAssertEqual(ImageSnapshotSizes.bytes(appRoot: root.path, digestHex: "def"), 0)
        XCTAssertNil(ImageSnapshotSizes.bytes(appRoot: root.path, digestHex: ".."))
    }

    func testPrunePlanAndContainerResourceDefaults() throws {
        var webDetails = ContainerDetails()
        webDetails.mounts = [.init(kind: "volume", source: "pgdata", destination: "/data", readOnly: false)]
        var seedDetails = ContainerDetails()
        seedDetails.mounts = [.init(kind: "volume", source: "seed-data", destination: "/seed", readOnly: false)]
        let containers: [ContainerRow] = [
            ContainerRow(id: "web", name: "web", image: "web-api:dev", state: "running", status: "2 CPU", ports: "", details: webDetails),
            ContainerRow(id: "job-old", name: "job-old", image: "web-api:dev", state: "stopped", status: "1 CPU", ports: ""),
            ContainerRow(id: "job-seed", name: "job-seed", image: "postgres:17", state: "stopped", status: "1 CPU", ports: "", details: seedDetails),
        ]
        let volumes: [VolumeRecord] = [
            VolumeRecord(name: "pgdata", driver: "local", usedBytes: 1_200_000_000),
            VolumeRecord(name: "seed-data", driver: "local", usedBytes: 300_000_000),
            VolumeRecord(name: "scratch", driver: "local", usedBytes: 40_000_000),
        ]
        let images: [ImageRow] = [
            ImageRow(reference: "web-api:dev", repository: "web-api", tag: "dev", digest: "sha256:111", size: "182 MB", sizeBytes: 182_000_000),
            ImageRow(reference: "postgres:17", repository: "postgres", tag: "17", digest: "sha256:222", size: "438 MB", sizeBytes: 438_000_000),
            ImageRow(reference: "golang:1.23", repository: "golang", tag: "1.23", digest: "sha256:555", size: "812 MB", sizeBytes: 812_000_000),
            ImageRow(reference: "web-api@sha256:7c90e1f4ab21", repository: "web-api", tag: "<none>", digest: "sha256:7c90e1f4ab21", size: "176 MB", sizeBytes: 176_000_000),
        ]
        let builder = BuilderStatus(id: "buildkit", state: "running", image: "ghcr.io/apple/container-builder-shim/builder:0.13.3")
        let overview = DiskOverview.build(diskUsage: nil, containers: containers, volumes: volumes, images: images, clusters: [], machines: [],
                                          builder: builder, bundleSizes: ["web": 200_000_000, "job-old": 150_000_000, "job-seed": 50_000_000,
                                                                          "buildkit": 900_000_000], hostDisk: nil)
        let now = Date(timeIntervalSince1970: 2_000_000_000)

        // Default: stopped containers, plus dangling images through image prune.
        let basic = PrunePlan.make(overview: overview, containers: containers, volumes: volumes, options: PruneOptions(containers: true), lastActive: [:], now: now)
        XCTAssertEqual(basic.commands, [["delete", "job-old", "job-seed"], ["image", "prune"]])
        XCTAssertTrue(basic.report().contains("Stopped containers (2"))
        XCTAssertFalse(basic.commands.contains { $0.contains("--all") })

        // Everything: volumes only the deleted containers mounted and images only they used go too; never `prune` or `--all`.
        let all = PrunePlan.make(overview: overview, containers: containers, volumes: volumes,
                                 options: try PruneOptions.parse(["--all", "--volumes"]), lastActive: [:], now: now)
        XCTAssertEqual(all.commands.first, ["delete", "job-old", "job-seed"])
        XCTAssertEqual(Set(all.commands[1]), Set(["volume", "delete", "seed-data", "scratch"]))
        XCTAssertEqual(all.commands[2], ["image", "delete", "golang:1.23", "postgres:17"])
        XCTAssertEqual(Array(all.commands.suffix(2)), [["image", "prune"], ["builder", "delete", "--force"]])
        XCTAssertFalse(all.commands.contains(["prune"]))

        // --older-than keeps recently active stopped containers, and with them their volumes and images.
        let lastActive = ["job-old": now.addingTimeInterval(-10 * 86_400), "job-seed": now.addingTimeInterval(-86_400)]
        let aged = PrunePlan.make(overview: overview, containers: containers, volumes: volumes,
                                  options: PruneOptions(containers: true, images: true, volumes: true, olderThan: 7 * 86_400),
                                  lastActive: lastActive, now: now)
        XCTAssertEqual(aged.commands, [["delete", "job-old"], ["volume", "delete", "scratch"], ["image", "delete", "golang:1.23"], ["image", "prune"]])
        XCTAssertEqual(aged.keptRecent, ["job-seed"])
        XCTAssertTrue(aged.report().contains("Kept, active more recently"))
        // --all alone keeps every volume.
        XCTAssertFalse(PrunePlan.make(overview: overview, containers: containers, volumes: volumes,
                                      options: try PruneOptions.parse(["--all"]), lastActive: [:], now: now)
            .commands.contains { $0.starts(with: ["volume"]) })
        // A cluster sharing the image store (or an unreadable cluster list) keeps every image, dangling ones too.
        XCTAssertNil(PrunePlan.imageHold(clusters: []))
        XCTAssertNil(PrunePlan.imageHold(clusters: [ClusterRecord(name: "dev", kubernetesVersion: "v1.35.5", state: .running, nodes: [])]))
        XCTAssertNotNil(PrunePlan.imageHold(clusters: nil))
        let hold = PrunePlan.imageHold(clusters: [ClusterRecord(name: "dev", kubernetesVersion: "v1.35.5", sharedImageStore: true, state: .running, nodes: [])])
        XCTAssertNotNil(hold)
        let held = PrunePlan.make(overview: overview, containers: containers, volumes: volumes,
                                  options: try PruneOptions.parse(["--all"]), lastActive: [:], imageHold: hold, now: now)
        XCTAssertEqual(held.commands, [["delete", "job-old", "job-seed"], ["builder", "delete", "--force"]])
        XCTAssertTrue(held.report().contains("Images kept: cluster dev shares"))
        XCTAssertTrue(PrunePlan.make(overview: overview, containers: containers, volumes: volumes,
                                     options: PruneOptions(volumes: true), lastActive: [:], imageHold: hold, now: now).notes.isEmpty)
        // Dangling images go with containers or images only, not with --volumes or --build-cache alone.
        XCTAssertEqual(PrunePlan.make(overview: overview, containers: containers, volumes: volumes,
                                      options: PruneOptions(buildCache: true), lastActive: [:], now: now).commands,
                       [["builder", "delete", "--force"]])
        // A container without any known activity date is never old enough.
        XCTAssertEqual(PrunePlan.make(overview: overview, containers: containers, volumes: volumes,
                                      options: PruneOptions(containers: true, olderThan: 60), lastActive: [:], now: now).keptRecent.count, 2)

        // [container] cpus/memory in config.toml: read, write back without touching other lines, refuse other spellings.
        let toml = "# mine\n[container]\ncpus = 2 # two\n\n[container.dns]\ndomain = \"corp\"\n"
        XCTAssertEqual(try ContainerResourceDefaults.read(toml: toml), .init(cpus: 2))
        let written = try ContainerResourceDefaults.applied(.init(cpus: 2, memory: "512m"), to: toml)
        XCTAssertEqual(written, "# mine\n[container]\ncpus = 2\nmemory = \"512m\"\n\n[container.dns]\ndomain = \"corp\"\n")
        XCTAssertEqual(try ContainerResourceDefaults.read(toml: written), .init(cpus: 2, memory: "512m"))
        XCTAssertEqual(try ContainerResourceDefaults.applied(.init(), to: written), "# mine\n[container]\n\n[container.dns]\ndomain = \"corp\"\n")
        XCTAssertEqual(try ContainerResourceDefaults.applied(.init(memory: "2g"), to: ""), "[container]\nmemory = \"2g\"\n")
        XCTAssertEqual(try ContainerResourceDefaults.applied(.init(cpus: 1), to: "[build]\ndebug = true\n"),
                       "[build]\ndebug = true\n\n[container]\ncpus = 1\n")
        XCTAssertEqual(try ContainerResourceDefaults.read(toml: "[container]\nmemory = '1gb'\n"), .init(memory: "1gb"))
        XCTAssertThrowsError(try ContainerResourceDefaults.read(toml: "container.cpus = 2\n"))
        XCTAssertThrowsError(try ContainerResourceDefaults.read(toml: "[container]\ncpus = \"2\"\n"))
        XCTAssertThrowsError(try ContainerResourceDefaults.read(toml: "[container]\nmemory = 1\n"))
        XCTAssertThrowsError(try ContainerResourceDefaults.applied(.init(memory: "1024"), to: ""))
        XCTAssertNil(ContainerResourceDefaults.problem(cpus: "", memory: ""))
        XCTAssertNil(ContainerResourceDefaults.problem(cpus: "8", memory: "2GiB"))
        XCTAssertNotNil(ContainerResourceDefaults.problem(cpus: "0", memory: ""))
        XCTAssertNotNil(ContainerResourceDefaults.problem(cpus: "", memory: "2 g"))
        XCTAssertEqual(ContainerResourceDefaults.inUse(properties: #"{"container":{"cpus":4,"memory":"1gb"},"build":{"debug":false}}"#),
                       .init(cpus: 4, memory: "1gb"))
        XCTAssertEqual(ContainerResourceDefaults.inUse(properties: "{}"), .init())
    }

    func testSwitchboardCrispHelpers() throws {
        // Exec exit labels and container fault cause text (1.8.0 container status carries no exit code)
        XCTAssertEqual(SwitchboardFault.exitLabel(137), "exit 137 · often out of memory")
        XCTAssertEqual(SwitchboardFault.exitLabel(1), "exit 1")
        XCTAssertEqual(SwitchboardFault.containerCauseText(state: "unknown"), "state unknown")
        XCTAssertNil(SwitchboardFault.containerCauseText(state: "stopped"))
        XCTAssertNil(SwitchboardFault.containerCauseText(state: "running"))

        // Storage (Column 02) related volumes & images for a selected container
        var details = ContainerDetails()
        details.mounts = [
            .init(kind: "volume", source: "pgdata", destination: "/var/lib/postgresql/data", readOnly: false),
            .init(kind: "bind", source: "/tmp/host", destination: "/mnt/host", readOnly: true)
        ]
        let pg = ContainerRow(id: "postgres", name: "postgres", image: "postgres:17", state: "running", status: "", ports: "", details: details)
        let img = ImageRow(reference: "docker.io/library/postgres:17", repository: "docker.io/library/postgres", tag: "17", digest: "sha256:abc", size: "438M")
        let related = SwitchboardTrace.relatedStorageIDs(for: .container("postgres"), containers: [pg], images: [img])
        XCTAssertEqual(related, [.volume("pgdata"), .image("docker.io/library/postgres:17")])
        XCTAssertTrue(SwitchboardTrace.relatedStorageIDs(for: .volume("pgdata"), containers: [pg], images: [img]).isEmpty)
    }

    func testSwitchboardColumnLayout() {
        // Default launch state keeps all three columns open; launch-collapsed Clusters & VMs starts with clusters collapsed only.
        let defaultLayout = SwitchboardColumnLayout()
        XCTAssertFalse(defaultLayout.containersCollapsed)
        XCTAssertFalse(defaultLayout.storageCollapsed)
        XCTAssertFalse(defaultLayout.clustersCollapsed)

        let launchCollapsed = SwitchboardColumnLayout(clustersCollapsed: true)
        XCTAssertFalse(launchCollapsed.containersCollapsed)
        XCTAssertFalse(launchCollapsed.storageCollapsed)
        XCTAssertTrue(launchCollapsed.clustersCollapsed)

        // Initializing with all three collapsed still keeps at least one column open.
        let clamped = SwitchboardColumnLayout(containersCollapsed: true, storageCollapsed: true, clustersCollapsed: true)
        XCTAssertFalse(clamped.containersCollapsed && clamped.storageCollapsed && clamped.clustersCollapsed)

        // Toggle & setCollapsed enforce "keep at least one column open".
        var layout = SwitchboardColumnLayout()
        XCTAssertTrue(layout.toggle(.containers))
        XCTAssertTrue(layout.containersCollapsed)
        XCTAssertTrue(layout.toggle(.storage))
        XCTAssertTrue(layout.storageCollapsed)
        XCTAssertFalse(layout.toggle(.clusters))
        XCTAssertFalse(layout.clustersCollapsed)
        XCTAssertFalse(layout.setCollapsed(true, for: .clusters))
        XCTAssertFalse(layout.clustersCollapsed)
        XCTAssertTrue(layout.setCollapsed(false, for: .storage))
        XCTAssertFalse(layout.storageCollapsed)
        XCTAssertTrue(layout.setCollapsed(true, for: .clusters))
        XCTAssertTrue(layout.clustersCollapsed)

        // Width allocation across 1120 (min), 1280, and 1440 for every valid collapse combination.
        let validCombinations: [(Bool, Bool, Bool)] = [
            (false, false, false),
            (false, false, true),
            (true, false, false),
            (false, true, false),
            (false, true, true),
            (true, false, true),
            (true, true, false)
        ]
        for width in [1120.0, 1280.0, 1440.0] {
            let contentWidth = width - 56
            let open = SwitchboardColumnLayout().widths(totalWidth: width)
            XCTAssertGreaterThan(open.storage, open.clusters)
            XCTAssertGreaterThan(open.containers, open.storage)
            XCTAssertTrue(open.storage >= 300)

            let noClusters = SwitchboardColumnLayout(clustersCollapsed: true).widths(totalWidth: width)
            XCTAssertGreaterThan(noClusters.storage, open.storage + 200)

            let noContainers = SwitchboardColumnLayout(containersCollapsed: true).widths(totalWidth: width)
            XCTAssertGreaterThan(noContainers.storage, noContainers.clusters)

            let noStorage = SwitchboardColumnLayout(storageCollapsed: true).widths(totalWidth: width)
            XCTAssertGreaterThan(noStorage.containers, noStorage.clusters)

            for (c1, c2, c3) in validCombinations {
                let w = SwitchboardColumnLayout(containersCollapsed: c1, storageCollapsed: c2, clustersCollapsed: c3).widths(totalWidth: width)
                XCTAssertEqual(w.containers + w.storage + w.clusters, contentWidth)
                if c1 { XCTAssertEqual(w.containers, 38) } else { XCTAssertGreaterThan(w.containers, 38) }
                if c2 { XCTAssertEqual(w.storage, 38) } else { XCTAssertGreaterThan(w.storage, 38) }
                if c3 { XCTAssertEqual(w.clusters, 38) } else { XCTAssertGreaterThan(w.clusters, 38) }
            }

            // Single open column takes the full remaining width minus both rails.
            let onlyContainers = SwitchboardColumnLayout(containersCollapsed: false, storageCollapsed: true, clustersCollapsed: true).widths(totalWidth: width)
            XCTAssertEqual(onlyContainers.containers, contentWidth - 76)
            let onlyStorage = SwitchboardColumnLayout(containersCollapsed: true, storageCollapsed: false, clustersCollapsed: true).widths(totalWidth: width)
            XCTAssertEqual(onlyStorage.storage, contentWidth - 76)
            let onlyClusters = SwitchboardColumnLayout(containersCollapsed: true, storageCollapsed: true, clustersCollapsed: false).widths(totalWidth: width)
            XCTAssertEqual(onlyClusters.clusters, contentWidth - 76)
        }
    }

    func testInspectSearchAndJSONPath() {
        let json = JSONText.pretty(#"[{"id":"sha256:1","configuration":{"labels":{"com.example.role":"Web","tier":"web"},"env":["PATH=/bin","WEB_PORT=80"]},"tags":["web:latest"]}]"#)
        let text = json as NSString

        // Case-insensitive, in order, UTF-16 ranges, whitespace around the query ignored.
        let hits = TextSearch.ranges(of: "  WEB ", in: json)
        XCTAssertEqual(hits.count, 4)
        XCTAssertTrue(hits.allSatisfy { text.substring(with: $0).lowercased() == "web" })
        XCTAssertEqual(hits.map(\.location), hits.map(\.location).sorted())
        XCTAssertTrue(TextSearch.ranges(of: "   ", in: json).isEmpty)
        XCTAssertTrue(TextSearch.ranges(of: "nothing-here", in: json).isEmpty)
        XCTAssertEqual(TextSearch.ranges(of: "aa", in: "aaaa").map(\.location), [0, 2])
        XCTAssertEqual(TextSearch.ranges(of: "e", in: json, limit: 3).count, 3)
        XCTAssertEqual(TextSearch.ranges(of: "ü", in: "😀 Grün").first?.location, 5)

        // Stepping wraps both ways and starts at the right end.
        XCTAssertEqual(TextSearch.step(nil, by: 1, count: 4), 0)
        XCTAssertEqual(TextSearch.step(nil, by: -1, count: 4), 3)
        XCTAssertEqual(TextSearch.step(3, by: 1, count: 4), 0)
        XCTAssertEqual(TextSearch.step(0, by: -1, count: 4), 3)
        XCTAssertEqual(TextSearch.step(9, by: 1, count: 4), 0)
        XCTAssertNil(TextSearch.step(0, by: 1, count: 0))

        // jq paths for values, keys, array elements and keys that need quoting.
        func path(_ needle: String) -> String? { JSONPath.at(utf16Offset: text.range(of: needle).location, in: json) }
        XCTAssertEqual(path("sha256:1"), ".[0].id")
        XCTAssertEqual(path("Web"), ".[0].configuration.labels[\"com.example.role\"]")
        XCTAssertEqual(path("example"), ".[0].configuration.labels[\"com.example.role\"]")
        XCTAssertEqual(path("\"tier\""), ".[0].configuration.labels.tier")
        XCTAssertEqual(path("WEB_PORT"), ".[0].configuration.env[1]")
        XCTAssertEqual(path("web:latest"), ".[0].tags[0]")
        XCTAssertEqual(path("configuration"), ".[0].configuration")
        XCTAssertEqual(JSONPath.at(utf16Offset: 0, in: json), ".")
        XCTAssertEqual(JSONPath.at(utf16Offset: 4, in: #"{"a\"b": 1}"#), #".["a\"b"]"#)
        XCTAssertEqual(JSONPath.at(utf16Offset: 13, in: #"{"a": {"b": [1, 2"#), ".a.b[0]")
        XCTAssertNil(JSONPath.at(utf16Offset: 2, in: "Engine is not running."))
    }

    func testStatsHistoryCoreLogic() throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        // 1) Retention cutoffs, 1 s sampling cadence (10 s on the CLI fallback) & collection policy
        XCTAssertEqual(StatsHistory.sampleIntervalSeconds, 1)
        XCTAssertEqual(StatsHistory.fallbackSampleIntervalSeconds, 10)
        XCTAssertEqual(StatsTimeRange.oneHour.bucketStrideSeconds, 10)
        XCTAssertEqual(StatsTimeRange.oneHour.gapThresholdSeconds, 30)
        XCTAssertFalse(StatsRetention.off.isEnabled)
        XCTAssertTrue(StatsRetention.sevenDays.isEnabled)
        XCTAssertEqual(StatsRetention.oneDay.days, 1)
        XCTAssertEqual(StatsRetention.sevenDays.days, 7)
        XCTAssertEqual(StatsRetention.thirtyDays.days, 30)
        // Any number of days, stored as `<days>d`; the old picker values read the same.
        XCTAssertEqual(StatsRetention(rawValue: "7d"), .sevenDays)
        XCTAssertEqual(StatsRetention(rawValue: "off"), .off)
        XCTAssertEqual(StatsRetention(rawValue: "45d")?.days, 45)
        XCTAssertEqual(StatsRetention(days: 45).rawValue, "45d")
        XCTAssertEqual(StatsRetention(days: 45).label, "45 days")
        XCTAssertEqual(StatsRetention.oneDay.label, "1 day")
        XCTAssertNil(StatsRetention(rawValue: "0d"))
        XCTAssertNil(StatsRetention(rawValue: "400d"))
        XCTAssertNil(StatsRetention(rawValue: "7"))
        XCTAssertEqual(StatsRetention(days: 1_000).days, 365)
        XCTAssertFalse(StatsRetention(days: -3).isEnabled)
        XCTAssertEqual(now.timeIntervalSince(StatsRetention(days: 45).rollupCutoff(now: now)), 45 * 86_400)
        // Sampling interval from Settings: 1 to 10 whole seconds, used only while something is stored.
        XCTAssertEqual(StatsHistory.configuredInterval(nil), 1)
        XCTAssertEqual(StatsHistory.configuredInterval(5), 5)
        XCTAssertEqual(StatsHistory.configuredInterval("3"), 3)
        XCTAssertEqual(StatsHistory.configuredInterval(0), 1)
        XCTAssertEqual(StatsHistory.configuredInterval(60), 10)
        XCTAssertEqual(StatsHistory.sampleInterval(usingCLI: false, retention: .sevenDays, sampling: true, configured: 5), 5)
        XCTAssertEqual(StatsHistory.sampleInterval(usingCLI: true, retention: .sevenDays, sampling: true, configured: 5), 10)
        XCTAssertEqual(StatsHistory.sampleInterval(usingCLI: false, retention: .off, sampling: true, configured: 2), 10)
        XCTAssertEqual(now.timeIntervalSince(StatsRetention.sevenDays.rawCutoff(now: now)), 86_400)
        XCTAssertEqual(now.timeIntervalSince(StatsRetention.sevenDays.rollupCutoff(now: now)), 7 * 86_400)
        XCTAssertEqual(StatsRetention.pruneIntervalSeconds, 3_600)
        XCTAssertFalse(StatsHistory.shouldSample(engineRunning: false, isActive: true, retention: .sevenDays))
        XCTAssertTrue(StatsHistory.shouldSample(engineRunning: true, isActive: true, retention: .off))
        XCTAssertTrue(StatsHistory.shouldSample(engineRunning: true, isActive: false, retention: .sevenDays))
        XCTAssertFalse(StatsHistory.shouldSample(engineRunning: true, isActive: false, retention: .off))

        let runningCtr = ContainerRow(id: "web", name: "web", image: "nginx", state: "running", status: "", ports: "")
        let stoppedCtr = ContainerRow(id: "job", name: "job", image: "alpine", state: "stopped", status: "", ports: "")
        let sampleCluster = ClusterRecord(name: "dev", kubernetesVersion: "v1.32.2", state: .degraded, nodes: [
            .init(name: "dev", roles: ["control-plane"], state: "running"),
            .init(name: "dev-worker-1", roles: ["worker"], state: "stopped")
        ])
        XCTAssertEqual(StatsHistory.targetIDs(containers: [runningCtr, stoppedCtr], clusters: [sampleCluster], includeClusterNodes: true), ["web", "dev"])
        XCTAssertEqual(StatsHistory.targetIDs(containers: [runningCtr, stoppedCtr], clusters: [sampleCluster], includeClusterNodes: false), ["web"])

        // 2) Rate derivation: normal delta, idle -> 0, counter reset (restart) -> nil, across gap -> nil
        XCTAssertEqual(StatsHistory.deriveRate(earlier: 1_000, later: 11_000, interval: 10), 1_000)
        XCTAssertEqual(StatsHistory.deriveRate(earlier: 1_000, later: 1_000, interval: 10), 0)
        XCTAssertNil(StatsHistory.deriveRate(earlier: 9_000, later: 500, interval: 10))
        XCTAssertNil(StatsHistory.deriveRate(earlier: 1_000, later: 7_000, interval: 90, maxGap: 60))
        XCTAssertNil(StatsHistory.deriveRate(earlier: 1_000, later: 7_000, interval: 0))
        XCTAssertNil(StatsHistory.deriveRate(earlier: nil, later: 7_000, interval: 10))

        // 3) 1-minute rollup with context sample across minute boundary (including block I/O & PIDs)
        let m0: Int64 = 1_759_999_920 // aligned to 60 s
        let rawSamples: [StatsSample] = [
            StatsSample(containerID: "web", timestamp: Date(timeIntervalSince1970: Double(m0) - 6),
                        cpuPercent: 10, memoryUsageBytes: 100_000_000, memoryLimitBytes: 512_000_000,
                        networkRxBytes: 10_000, networkTxBytes: 5_000, blockReadBytes: 2_000, blockWriteBytes: 1_000, numProcesses: 10),
            StatsSample(containerID: "web", timestamp: Date(timeIntervalSince1970: Double(m0)),
                        cpuPercent: 20, memoryUsageBytes: 120_000_000, memoryLimitBytes: 512_000_000,
                        networkRxBytes: 16_000, networkTxBytes: 8_000, blockReadBytes: 5_000, blockWriteBytes: 4_000, numProcesses: 12),
            StatsSample(containerID: "web", timestamp: Date(timeIntervalSince1970: Double(m0) + 6),
                        cpuPercent: 40, memoryUsageBytes: 160_000_000, memoryLimitBytes: 512_000_000,
                        networkRxBytes: 28_000, networkTxBytes: 11_000, blockReadBytes: 11_000, blockWriteBytes: 7_000, numProcesses: 16)
        ]
        let bucket = try XCTUnwrap(StatsHistory.rollupMinute(containerID: "web", bucketStart: m0, samplesIncludingContext: rawSamples))
        XCTAssertEqual(bucket.bucketStart, m0)
        XCTAssertEqual(bucket.sampleCount, 2)
        XCTAssertEqual(bucket.cpuAvg, 30)
        XCTAssertEqual(bucket.cpuMax, 40)
        XCTAssertEqual(bucket.memoryAvgBytes, 140_000_000)
        XCTAssertEqual(bucket.memoryMaxBytes, 160_000_000)
        XCTAssertEqual(bucket.memoryLimitBytes, 512_000_000)
        // First rate: (16000-10000)/6 = 1000, second rate: (28000-16000)/6 = 2000 -> avg 1500
        XCTAssertEqual(bucket.netRxRateAvg, 1_500)
        XCTAssertEqual(bucket.netTxRateAvg, 500)
        XCTAssertEqual(bucket.blockReadRateAvg, 750)
        XCTAssertEqual(bucket.blockWriteRateAvg, 500)
        XCTAssertEqual(bucket.pidsAvg, 14)
        XCTAssertEqual(bucket.pidsMax, 16)

        // 4) Downsampling caps output at <= maxPoints while preserving peaks & weighted averages
        let hourStart = now.addingTimeInterval(-3_600)
        let denseRaw = (0..<360).map { (i: Int) -> StatsSample in
            let cpu: Double = i == 180 ? 185 : 25
            let offset = TimeInterval(i * 10)
            return StatsSample(
                containerID: "web",
                timestamp: hourStart.addingTimeInterval(offset),
                cpuPercent: cpu,
                memoryUsageBytes: 128_000_000,
                memoryLimitBytes: 512_000_000,
                networkRxBytes: UInt64(i) * 10_000,
                networkTxBytes: UInt64(i) * 5_000,
                numProcesses: 12
            )
        }
        let oneHourSeries = StatsHistory.buildSeries(fromRaw: denseRaw, range: .oneHour, startDate: hourStart, endDate: now)
        XCTAssertTrue(oneHourSeries.points.count <= StatsTimeRange.oneHour.maxPoints)
        XCTAssertEqual(oneHourSeries.points.count, 360)
        XCTAssertEqual(oneHourSeries.cpuPeak, 185)
        XCTAssertFalse(oneHourSeries.hasGaps)

        // 7D minute buckets (10,080 minutes) downsample cleanly to <= 360 points and preserve max peak
        let weekStartEpoch = Int64(floor(now.addingTimeInterval(-604_800).timeIntervalSince1970 / 60.0)) * 60
        let weekBuckets = (0..<10_080).map { (i: Int) -> StatsMinuteBucket in
            let cpuMax: Double = i == 5_000 ? 192 : 30
            let start: Int64 = weekStartEpoch + Int64(i * 60)
            return StatsMinuteBucket(
                containerID: "web",
                bucketStart: start,
                sampleCount: 10,
                cpuAvg: 20,
                cpuMax: cpuMax,
                memoryAvgBytes: 200_000_000,
                memoryMaxBytes: 240_000_000,
                memoryLimitBytes: 512_000_000,
                netRxRateAvg: 12_000,
                netTxRateAvg: 4_000,
                pidsAvg: 14,
                pidsMax: 18
            )
        }
        let weekSeries = StatsHistory.buildSeries(
            fromBuckets: weekBuckets,
            range: .sevenDays,
            startDate: now.addingTimeInterval(-604_800),
            endDate: now
        )
        XCTAssertTrue(weekSeries.points.count <= StatsTimeRange.sevenDays.maxPoints)
        XCTAssertEqual(weekSeries.cpuPeak, 192)
        XCTAssertFalse(weekSeries.hasGaps)

        // 5) Gap detection: 10 s cadence stays contiguous; >= 1 min outage breaks into segments; leading edge before first sample is NOT a gap.
        let youngContainer = [
            StatsSample(containerID: "new", timestamp: now.addingTimeInterval(-30), cpuPercent: 15, memoryUsageBytes: 100),
            StatsSample(containerID: "new", timestamp: now.addingTimeInterval(-20), cpuPercent: 18, memoryUsageBytes: 100),
            StatsSample(containerID: "new", timestamp: now.addingTimeInterval(-10), cpuPercent: 21, memoryUsageBytes: 100)
        ]
        let youngOn7D = StatsHistory.buildSeries(fromRaw: youngContainer, range: .sevenDays, startDate: now.addingTimeInterval(-604_800), endDate: now)
        XCTAssertFalse(youngOn7D.hasGaps)
        XCTAssertEqual(youngOn7D.cpuAvg, 18)

        // Optional CPU: nil CPU samples are skipped rather than recorded as 0%.
        let nilCPUMinute: Int64 = m0 + 60
        let mixedCPU = [
            StatsSample(containerID: "web", timestamp: Date(timeIntervalSince1970: Double(nilCPUMinute)), cpuPercent: nil, memoryUsageBytes: 100_000_000),
            StatsSample(containerID: "web", timestamp: Date(timeIntervalSince1970: Double(nilCPUMinute) + 10), cpuPercent: 40, memoryUsageBytes: 120_000_000)
        ]
        let mixedBucket = try XCTUnwrap(StatsHistory.rollupMinute(containerID: "web", bucketStart: nilCPUMinute, samplesIncludingContext: mixedCPU))
        XCTAssertEqual(mixedBucket.cpuAvg, 40)
        XCTAssertEqual(mixedBucket.cpuMax, 40)
        let onlyNilBucket = try XCTUnwrap(StatsHistory.rollupMinute(containerID: "web", bucketStart: nilCPUMinute, samplesIncludingContext: [mixedCPU[0]]))
        XCTAssertNil(onlyNilBucket.cpuAvg)
        XCTAssertNil(onlyNilBucket.cpuMax)

        // Round x-axis ticks and binary-round memory y-axis ticks
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let tickEnd = Date(timeIntervalSince1970: 1_760_000_280) // odd minute (:18)
        let oneHourTicks = StatsHistory.xAxisTicks(from: tickEnd.addingTimeInterval(-3_600), to: tickEnd, range: .oneHour, compact: false, calendar: utcCal)
        XCTAssertEqual(oneHourTicks.count, 4)
        XCTAssertTrue(oneHourTicks.allSatisfy { utcCal.component(.minute, from: $0) % 15 == 0 })

        let sixHourTicks = StatsHistory.xAxisTicks(from: tickEnd.addingTimeInterval(-21_600), to: tickEnd, range: .sixHours, compact: false, calendar: utcCal)
        XCTAssertTrue(sixHourTicks.count >= 2 && sixHourTicks.count <= 4)
        XCTAssertTrue(sixHourTicks.allSatisfy { utcCal.component(.minute, from: $0) == 0 && utcCal.component(.hour, from: $0) % 2 == 0 })

        let dayTicks = StatsHistory.xAxisTicks(from: tickEnd.addingTimeInterval(-86_400), to: tickEnd, range: .twentyFourHours, compact: false, calendar: utcCal)
        XCTAssertEqual(dayTicks.count, 4)
        XCTAssertTrue(dayTicks.allSatisfy { utcCal.component(.minute, from: $0) == 0 && utcCal.component(.hour, from: $0) % 6 == 0 })

        let weekTicks = StatsHistory.xAxisTicks(from: tickEnd.addingTimeInterval(-604_800), to: tickEnd, range: .sevenDays, compact: false, calendar: utcCal)
        XCTAssertEqual(weekTicks.count, 7)
        XCTAssertTrue(weekTicks.allSatisfy { utcCal.component(.hour, from: $0) == 0 && utcCal.component(.minute, from: $0) == 0 })

        let mem512 = StatsHistory.memoryAxisScale(peakBytes: 180 * 1_048_576, limitBytes: 512 * 1_048_576)
        XCTAssertEqual(mem512.ticks.map(StatsHistory.formatBytesCompact), ["0", "256M", "512M"])
        let mem1G = StatsHistory.memoryAxisScale(peakBytes: 310 * 1_048_576, limitBytes: 1_024 * 1_048_576)
        XCTAssertEqual(mem1G.ticks.map(StatsHistory.formatBytesCompact), ["0", "512M", "1.0G"])
        let mem256 = StatsHistory.memoryAxisScale(peakBytes: 110 * 1_048_576, limitBytes: 256 * 1_048_576)
        XCTAssertEqual(mem256.ticks.map(StatsHistory.formatBytesCompact), ["0", "128M", "256M"])

        let gappedSamples: [StatsSample] = [
            StatsSample(containerID: "web", timestamp: hourStart.addingTimeInterval(60), cpuPercent: 10, memoryUsageBytes: 100),
            StatsSample(containerID: "web", timestamp: hourStart.addingTimeInterval(80), cpuPercent: 12, memoryUsageBytes: 100),
            // 5-minute gap (300 s > 45 s threshold)
            StatsSample(containerID: "web", timestamp: hourStart.addingTimeInterval(380), cpuPercent: 20, memoryUsageBytes: 100),
            // Another 5-minute gap leaving a lone point at the end
            StatsSample(containerID: "web", timestamp: hourStart.addingTimeInterval(680), cpuPercent: 25, memoryUsageBytes: 100)
        ]
        let gapped = StatsHistory.buildSeries(fromRaw: gappedSamples, range: .oneHour, startDate: hourStart, endDate: now)
        XCTAssertTrue(gapped.hasGaps)
        XCTAssertEqual(gapped.points.map(\.segmentID), [0, 0, 1, 2])
        XCTAssertEqual(gapped.singlePointSegments, [1, 2])

        // 6) Nearest point hover snapping refuses to snap across a wide gap
        let nearFirst = StatsHistory.nearestPoint(to: hourStart.addingTimeInterval(65), in: gapped.points, maxDistance: 30)
        XCTAssertEqual(nearFirst?.cpuPercent, 10)
        let inGap = StatsHistory.nearestPoint(to: hourStart.addingTimeInterval(240), in: gapped.points, maxDistance: 30)
        XCTAssertNil(inGap)

        // 7) CPU core parsing, recommended range, and compact formatting
        XCTAssertEqual(StatsHistory.parseCPUs(from: "2 CPU · 512 MB · 192.168.64.4"), 2)
        XCTAssertEqual(StatsHistory.parseCPUs(from: "4 CPU · 4 GB"), 4)
        XCTAssertNil(StatsHistory.parseCPUs(from: "? CPU · 512 MB"))
        XCTAssertEqual(StatsTimeRange.recommendedHistoryRange(for: now.addingTimeInterval(-600), now: now), .oneHour)
        XCTAssertEqual(StatsTimeRange.recommendedHistoryRange(for: now.addingTimeInterval(-7_200), now: now), .sixHours)
        XCTAssertEqual(StatsTimeRange.recommendedHistoryRange(for: now.addingTimeInterval(-40_000), now: now), .twentyFourHours)
        XCTAssertEqual(StatsTimeRange.recommendedHistoryRange(for: now.addingTimeInterval(-200_000), now: now), .sevenDays)
        XCTAssertEqual(StatsHistory.formatBytesCompact(512 * 1_048_576), "512M")
        XCTAssertEqual(StatsHistory.formatRate(24_000), "24K/s")
        XCTAssertEqual(StatsHistory.formatCPU(27.4), "27.4%")
        XCTAssertEqual(StatsHistory.formatCPU(184.2), "184%")
        XCTAssertEqual(StatsStorageSummary(sizeBytes: 1_258_291, containerCount: 9).label, "Stats history: 1.2 MB, 9 containers")
        XCTAssertEqual(StatsStorageSummary(sizeBytes: 253_952, containerCount: 1).label, "Stats history: 248 KB, 1 container")
        XCTAssertEqual(StatsStorageSummary(sizeBytes: 0, containerCount: 0).label, "No stored history")

        // 8) NativeParser.containers populates numeric cpus and memoryLimitBytes on ContainerDetails
        let ctrJSON = #"[{"configuration":{"id":"api","image":{"reference":"api:dev"},"resources":{"cpus":4,"memoryInBytes":1073741824}},"status":{"state":"running"}}]"#
        let parsedCtr = try XCTUnwrap(try NativeParser.containers(ctrJSON).first)
        XCTAssertEqual(parsedCtr.details?.cpus, 4)
        XCTAssertEqual(parsedCtr.details?.memoryLimitBytes, 1_073_741_824)
    }

    func testStatsSourceAbstraction() async throws {
        struct StubStatsSource: StatsSource {
            let rows: [ContainerStats]
            func readStats(ids: [String], consumer: StatsConsumer) async throws -> [ContainerStats] {
                let wanted = Set(ids)
                return rows.filter { wanted.contains($0.id) }
            }
        }
        let sampleJSON = #"[{"id":"web","cpuUtilization":0.42,"memoryUsageBytes":104857600,"numProcesses":8},{"id":"db","cpuUtilization":0.15,"memoryUsageBytes":209715200,"numProcesses":16}]"#
        let source: any StatsSource = StubStatsSource(rows: try NativeParser.stats(sampleJSON))
        let fetched = try await source.readStats(ids: ["web"])
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched[0].id, "web")
        XCTAssertEqual(fetched[0].cpuPercent, 42)

        // CLIStatsSource short-circuits empty ID lists without invoking any process.
        let cliSource = CLIStatsSource(config: RuntimeConfig(container: "/nonexistent/container"))
        XCTAssertTrue(try await cliSource.readStats(ids: []).isEmpty)
    }

    func testXPCStatsDecodingDeltaMathAndFallback() async throws {
        // 1) Fixture JSON decoding of `ContainerResource.ContainerStats` from XPC `statistics` data key.
        let fixture1 = Data(#"{"id":"web-api","memoryUsageBytes":188743680,"memoryLimitBytes":536870912,"cpuUsageUsec":10000000,"networkRxBytes":1200000,"networkTxBytes":450000,"blockReadBytes":81920,"blockWriteBytes":40960,"numProcesses":14}"#.utf8)
        let decoded1 = try XPCStatsProtocol.decodeStatistics(fixture1, expectedID: "web-api")
        XCTAssertEqual(decoded1.id, "web-api")
        XCTAssertEqual(decoded1.memoryUsageBytes, 188_743_680)
        XCTAssertEqual(decoded1.memoryLimitBytes, 536_870_912)
        XCTAssertEqual(decoded1.cpuUsageUsec, 10_000_000)
        XCTAssertEqual(decoded1.networkRxBytes, 1_200_000)
        XCTAssertEqual(decoded1.networkTxBytes, 450_000)
        XCTAssertEqual(decoded1.blockReadBytes, 81_920)
        XCTAssertEqual(decoded1.blockWriteBytes, 40_960)
        XCTAssertEqual(decoded1.numProcesses, 14)
        XCTAssertNil(decoded1.cpuUtilization)

        // Unknown / malformed shapes throw so FallbackStatsSource switches cleanly to CLI.
        XCTAssertThrowsError(try XPCStatsProtocol.decodeStatistics(Data(), expectedID: "web-api"))
        XCTAssertThrowsError(try XPCStatsProtocol.decodeStatistics(Data("[]".utf8), expectedID: "web-api"))
        XCTAssertThrowsError(try XPCStatsProtocol.decodeStatistics(Data(#"{"id":"other","cpuUsageUsec":10}"#.utf8), expectedID: "web-api"))
        XCTAssertThrowsError(try XPCStatsProtocol.decodeStatistics(Data(#"{"id":"web-api","unexpectedField":42}"#.utf8), expectedID: "web-api"))
        XCTAssertThrowsError(try XPCStatsProtocol.decodeStatistics(Data(#"{"id":"web-api","cpuUsageUsec":"not-a-number"}"#.utf8), expectedID: "web-api"))

        // 2) CPU % delta math from consecutive cumulative `cpuUsageUsec` readings (100% = 1 core).
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        var tracker = XPCStatsDeltaTracker()

        // First sample has no prior baseline -> cpuUtilization stays nil.
        let s0 = tracker.apply(to: decoded1, at: t0)
        XCTAssertNil(s0.cpuUtilization)

        // 10 s later: +15,000,000 usec across 10 s wall clock = 1.5 cores = 150%.
        let fixture2 = Data(#"{"id":"web-api","memoryUsageBytes":190000000,"memoryLimitBytes":536870912,"cpuUsageUsec":25000000,"networkRxBytes":1320000,"networkTxBytes":510000,"numProcesses":15}"#.utf8)
        let s1 = tracker.apply(to: try XPCStatsProtocol.decodeStatistics(fixture2), at: t0.addingTimeInterval(10))
        XCTAssertEqual(s1.cpuUtilization, 1.5)
        XCTAssertEqual(s1.cpuPercent, 150)

        // Near-simultaneous read (50 ms later, e.g. Live + 10 s poll overlap) reuses last CPU without jittering or shifting baseline.
        let sOverlap = tracker.apply(to: try XPCStatsProtocol.decodeStatistics(fixture2), at: t0.addingTimeInterval(10.05))
        XCTAssertEqual(sOverlap.cpuUtilization, 1.5)

        // Counter reset after container restart (currUsec < prevUsec) -> nil (a gap, not a fake 0%), never negative;
        // the reset reading becomes the new baseline, so the next tick has CPU again.
        let fixtureReset = Data(#"{"id":"web-api","memoryUsageBytes":64000000,"cpuUsageUsec":200000,"numProcesses":4}"#.utf8)
        let sReset = tracker.apply(to: try XPCStatsProtocol.decodeStatistics(fixtureReset), at: t0.addingTimeInterval(20))
        XCTAssertNil(sReset.cpuUtilization)
        XCTAssertNil(sReset.cpuPercent)
        let fixtureAfterReset = Data(#"{"id":"web-api","memoryUsageBytes":64000000,"cpuUsageUsec":5200000,"numProcesses":4}"#.utf8)
        let sAfterReset = tracker.apply(to: try XPCStatsProtocol.decodeStatistics(fixtureAfterReset), at: t0.addingTimeInterval(30))
        XCTAssertEqual(sAfterReset.cpuUtilization, 0.5)

        // Gap > maxInterval -> nil instead of smearing CPU across downtime.
        XCTAssertNil(XPCStatsDeltaTracker.cpuUtilization(earlierUsec: 1_000_000, laterUsec: 5_000_000, interval: 300, maxInterval: 120))

        // 3) FallbackStatsSource: latches ONLY on transport/schema failure (not per-ID serverError or single timeout), logs ONCE, retries XPC after 5 min.
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var _logs: [String] = []
            private var _primaryCalls = 0
            private var _fallbackCalls = 0
            private var _now = Date(timeIntervalSince1970: 1_760_000_000)
            private var _failPrimary = true
            func log(_ s: String) { lock.lock(); _logs.append(s); lock.unlock() }
            func incPrimary() { lock.lock(); _primaryCalls += 1; lock.unlock() }
            func incFallback() { lock.lock(); _fallbackCalls += 1; lock.unlock() }
            func advance(_ seconds: TimeInterval) { lock.lock(); _now = _now.addingTimeInterval(seconds); lock.unlock() }
            func setFailPrimary(_ value: Bool) { lock.lock(); _failPrimary = value; lock.unlock() }
            var now: Date { lock.lock(); defer { lock.unlock() }; return _now }
            var failPrimary: Bool { lock.lock(); defer { lock.unlock() }; return _failPrimary }
            var logs: [String] { lock.lock(); defer { lock.unlock() }; return _logs }
            var primaryCalls: Int { lock.lock(); defer { lock.unlock() }; return _primaryCalls }
            var fallbackCalls: Int { lock.lock(); defer { lock.unlock() }; return _fallbackCalls }
        }
        struct FlakyPrimary: StatsSource {
            let counter: Counter
            let error: Error
            let successRow: ContainerStats
            func readStats(ids: [String], consumer: StatsConsumer) async throws -> [ContainerStats] {
                counter.incPrimary()
                if counter.failPrimary { throw error }
                return [successRow]
            }
        }
        struct WorkingFallback: StatsSource {
            let counter: Counter
            let row: ContainerStats
            func readStats(ids: [String], consumer: StatsConsumer) async throws -> [ContainerStats] {
                counter.incFallback()
                return [row]
            }
        }

        // Transport failure latches fallback, logs once, and un-latches after the 5-minute retry interval.
        let c1 = Counter()
        let fallbackSource = FallbackStatsSource(
            primary: FlakyPrimary(counter: c1, error: XPCStatsError.serviceUnavailable("connection invalid"), successRow: s1),
            fallback: { WorkingFallback(counter: c1, row: s1) },
            retryInterval: 300,
            now: { c1.now },
            onFallback: { c1.log($0) }
        )
        let r1 = try await fallbackSource.readStats(ids: ["web-api"])
        XCTAssertEqual(r1.first?.id, "web-api")
        XCTAssertTrue(fallbackSource.isUsingFallback)
        XCTAssertEqual(c1.primaryCalls, 1)
        XCTAssertEqual(c1.fallbackCalls, 1)
        XCTAssertEqual(c1.logs.count, 1)

        // Within 5 minutes, calls go straight to CLI without retrying failed XPC or logging again.
        c1.advance(120)
        _ = try await fallbackSource.readStats(ids: ["web-api"])
        XCTAssertEqual(c1.primaryCalls, 1)
        XCTAssertEqual(c1.fallbackCalls, 2)
        XCTAssertEqual(c1.logs.count, 1)

        // After 5 minutes (300 s), FallbackStatsSource un-latches and recovers XPC when apiserver is back.
        c1.setFailPrimary(false)
        c1.advance(200)
        let recovered = try await fallbackSource.readStats(ids: ["web-api"])
        XCTAssertEqual(recovered.first?.id, "web-api")
        XCTAssertFalse(fallbackSource.isUsingFallback)
        XCTAssertEqual(c1.primaryCalls, 2)
        XCTAssertEqual(c1.fallbackCalls, 2)

        // Single timeout uses CLI for that tick without latching permanent fallback.
        let cTimeout = Counter()
        let timeoutSource = FallbackStatsSource(
            primary: FlakyPrimary(counter: cTimeout, error: XPCStatsError.timeout("web-api"), successRow: s1),
            fallback: { WorkingFallback(counter: cTimeout, row: s1) },
            now: { cTimeout.now },
            onFallback: { cTimeout.log($0) }
        )
        _ = try await timeoutSource.readStats(ids: ["web-api"])
        XCTAssertFalse(timeoutSource.isUsingFallback)
        XCTAssertEqual(cTimeout.primaryCalls, 1)
        XCTAssertEqual(cTimeout.fallbackCalls, 1)
        cTimeout.setFailPrimary(false)
        _ = try await timeoutSource.readStats(ids: ["web-api"])
        XCTAssertEqual(cTimeout.primaryCalls, 2)
        XCTAssertEqual(cTimeout.fallbackCalls, 1)

        // Repeated all-timeout reads (the apiserver never replies to an unknown route) latch fallback on the third in a row,
        // so a renamed route costs three request timeouts rather than one per tick; a success in between resets the count.
        let cRoute = Counter()
        let routeSource = FallbackStatsSource(
            primary: FlakyPrimary(counter: cRoute, error: XPCStatsError.timeout("web-api"), successRow: s1),
            fallback: { WorkingFallback(counter: cRoute, row: s1) },
            now: { cRoute.now },
            onFallback: { cRoute.log($0) }
        )
        _ = try await routeSource.readStats(ids: ["web-api"])
        cRoute.setFailPrimary(false)
        _ = try await routeSource.readStats(ids: ["web-api"])
        cRoute.setFailPrimary(true)
        _ = try await routeSource.readStats(ids: ["web-api"])
        _ = try await routeSource.readStats(ids: ["web-api"])
        XCTAssertFalse(routeSource.isUsingFallback)
        _ = try await routeSource.readStats(ids: ["web-api"])
        XCTAssertTrue(routeSource.isUsingFallback)
        XCTAssertEqual(cRoute.primaryCalls, 5)
        _ = try await routeSource.readStats(ids: ["web-api"])
        XCTAssertEqual(cRoute.primaryCalls, 5)
        XCTAssertEqual(cRoute.fallbackCalls, 5)

        // Per-ID serverError does NOT latch fallback or call CLI fallback.
        let cServerErr = Counter()
        let serverErrSource = FallbackStatsSource(
            primary: FlakyPrimary(counter: cServerErr, error: XPCStatsError.serverError("not found"), successRow: s1),
            fallback: { WorkingFallback(counter: cServerErr, row: s1) },
            now: { cServerErr.now },
            onFallback: { cServerErr.log($0) }
        )
        var sawServerError = false
        do { _ = try await serverErrSource.readStats(ids: ["gone"]) } catch { sawServerError = true }
        XCTAssertTrue(sawServerError)
        XCTAssertFalse(serverErrSource.isUsingFallback)
        XCTAssertEqual(cServerErr.fallbackCalls, 0)

        // Undecodable reply shape triggers CLI fallback and logs once.
        let c2 = Counter()
        let decodeFallback = FallbackStatsSource(
            primary: FlakyPrimary(counter: c2, error: XPCStatsError.unknownShape("missing statistics data"), successRow: s1),
            fallback: { WorkingFallback(counter: c2, row: s1) },
            now: { c2.now },
            onFallback: { c2.log($0) }
        )
        _ = try await decodeFallback.readStats(ids: ["web-api"])
        _ = try await decodeFallback.readStats(ids: ["web-api"])
        XCTAssertEqual(c2.primaryCalls, 1)
        XCTAssertEqual(c2.fallbackCalls, 2)
        XCTAssertEqual(c2.logs.count, 1)

        #if canImport(XPC)
        // 4) Real C XPC transport against a nonexistent Mach service cleanly fails and triggers single-logged fallback.
        let c3 = Counter()
        let missingXPC = XPCStatsSource(serviceName: "dev.aliver.arca.missing.\(UUID().uuidString)", requestTimeout: 1)
        let realFallback = FallbackStatsSource(
            primary: missingXPC,
            fallback: { WorkingFallback(counter: c3, row: s1) },
            onPrimaryReset: { missingXPC.reset() },
            onFallback: { c3.log($0) }
        )
        let r3 = try await realFallback.readStats(ids: ["web-api"])
        XCTAssertEqual(r3.first?.id, "web-api")
        XCTAssertTrue(realFallback.isUsingFallback)
        XCTAssertEqual(c3.fallbackCalls, 1)
        XCTAssertEqual(c3.logs.count, 1)
        missingXPC.invalidate()
        #endif
    }

    func testStatsDatabasePersistence() async throws {
        #if canImport(SQLite3)
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("arca-stats-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("stats.sqlite")
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        let db = StatsDatabase(url: dbURL, flushInterval: 60)

        // 1) Record samples across two containers (one container, one cluster node) — buffered before flush
        let baseMinute = now.addingTimeInterval(-120)
        var initialBatch: [StatsSample] = []
        for i in 0..<10 {
            let ts = baseMinute.addingTimeInterval(Double(i) * 6)
            initialBatch.append(StatsSample(
                containerID: "web-api",
                timestamp: ts,
                cpuPercent: 20 + Double(i) * 2,
                memoryUsageBytes: 180_000_000 + UInt64(i) * 1_000_000,
                memoryLimitBytes: 512_000_000,
                networkRxBytes: UInt64(i) * 60_000,
                networkTxBytes: UInt64(i) * 24_000,
                blockReadBytes: UInt64(i) * 12_000,
                blockWriteBytes: UInt64(i) * 6_000,
                numProcesses: 14
            ))
        }
        initialBatch.append(StatsSample(
            containerID: "cluster-dev-worker-1",
            timestamp: baseMinute.addingTimeInterval(30),
            cpuPercent: 55,
            memoryUsageBytes: 900_000_000,
            memoryLimitBytes: 2_000_000_000,
            numProcesses: 42
        ))

        await db.record(initialBatch, retention: .sevenDays, now: now)
        // Buffered samples are immediately visible to 1H and 6H queries even before flushing to disk.
        let preFlush1H = await db.query(containerID: "web-api", range: .oneHour, now: now)
        XCTAssertEqual(preFlush1H.points.count, 10)
        let preFlush6H = await db.query(containerID: "web-api", range: .sixHours, now: now)
        XCTAssertFalse(preFlush6H.isEmpty)

        // 2) Flush and verify persistence by reopening the SQLite file from a new StatsDatabase instance.
        await db.flush(retention: .sevenDays, now: now)
        XCTAssertEqual(await db.autoVacuumMode(), 2) // PRAGMA auto_vacuum = INCREMENTAL
        // `arca prune --older-than` reads each container's last activity read-only while the app keeps the file open.
        let activity = StatsDatabase.lastActivity(url: dbURL)
        XCTAssertEqual(Set(activity.keys), ["web-api", "cluster-dev-worker-1"])
        let webLast = activity["web-api"]?.timeIntervalSince1970 ?? 0
        XCTAssertTrue(webLast >= baseMinute.addingTimeInterval(54).timeIntervalSince1970 && webLast <= now.addingTimeInterval(60).timeIntervalSince1970)
        XCTAssertTrue(StatsDatabase.lastActivity(url: tempDir.appendingPathComponent("missing.sqlite")).isEmpty)
        let counts = await db.tierRowCounts()
        XCTAssertEqual(counts.raw, 11)
        XCTAssertGreaterThan(counts.m1, 0)
        XCTAssertEqual(counts.containers, 2)
        let summary = await db.storageSummary()
        XCTAssertGreaterThan(summary.sizeBytes, 0)
        XCTAssertEqual(summary.containerCount, 2)

        let reopened = StatsDatabase(url: dbURL, flushInterval: 60)
        let reopened1H = await reopened.query(containerID: "web-api", range: .oneHour, now: now)
        XCTAssertEqual(reopened1H.points.count, 10)
        XCTAssertEqual(reopened1H.memoryLimitBytes, 512_000_000)
        XCTAssertEqual(reopened1H.pidsPeak, 14)

        let nodeSeries = await reopened.query(containerID: "cluster-dev-worker-1", range: .oneHour, now: now)
        XCTAssertEqual(nodeSeries.points.count, 1)
        XCTAssertEqual(nodeSeries.cpuPeak, 55)

        let latestWeb = await reopened.latestTimestamp(containerID: "web-api")
        XCTAssertNotNil(latestWeb)

        // 3) Partial-stride tail merge: buffered samples in minute 3 do NOT overwrite earlier persisted minutes in that stride,
        //    even when context lookback reaches back into minute 2 (which had multiple samples).
        let strideBase: Int64 = (Int64(now.timeIntervalSince1970) / 300) * 300
        await reopened.record([
            StatsSample(containerID: "tail-test", timestamp: Date(timeIntervalSince1970: Double(strideBase) + 10), cpuPercent: 10, memoryUsageBytes: 100_000_000),
            StatsSample(containerID: "tail-test", timestamp: Date(timeIntervalSince1970: Double(strideBase) + 70), cpuPercent: 10, memoryUsageBytes: 100_000_000),
            StatsSample(containerID: "tail-test", timestamp: Date(timeIntervalSince1970: Double(strideBase) + 110), cpuPercent: 30, memoryUsageBytes: 100_000_000)
        ], retention: .sevenDays, now: now)
        await reopened.flush(retention: .sevenDays, now: now)
        // Now buffer one more sample in minute 3 at +130 (context lookback pulls +110 from minute 2, but minute 2's complete avg=20 must stay intact!).
        await reopened.record([
            StatsSample(containerID: "tail-test", timestamp: Date(timeIntervalSince1970: Double(strideBase) + 130), cpuPercent: 60, memoryUsageBytes: 100_000_000)
        ], retention: .sevenDays, now: now)
        let tail6H = await reopened.query(containerID: "tail-test", range: .sixHours, now: Date(timeIntervalSince1970: Double(strideBase) + 180))
        XCTAssertEqual(tail6H.points.count, 3)
        // Minute 1 = 10%, Minute 2 = 20% (NOT overwritten with partial 30%), Minute 3 = 60%
        XCTAssertEqual(tail6H.points[0].cpuPercent, 10)
        XCTAssertEqual(tail6H.points[1].cpuPercent, 20)
        XCTAssertEqual(tail6H.points[2].cpuPercent, 60)

        let recentRaw = await reopened.recentRawSamples(containerID: "tail-test", within: 300, now: Date(timeIntervalSince1970: Double(strideBase) + 180))
        XCTAssertEqual(recentRaw.count, 4)

        // Optional nil CPU in SQLite stays nil (no fake 0% written).
        await reopened.record([
            StatsSample(containerID: "nil-cpu", timestamp: Date(timeIntervalSince1970: Double(strideBase) + 10), cpuPercent: nil, memoryUsageBytes: 100_000_000)
        ], retention: .sevenDays, now: now)
        await reopened.flush(retention: .sevenDays, now: now)
        let nilSeries = await reopened.query(containerID: "nil-cpu", range: .oneHour, now: Date(timeIntervalSince1970: Double(strideBase) + 60))
        XCTAssertEqual(nilSeries.points.count, 1)
        XCTAssertNil(nilSeries.points[0].cpuPercent)
        XCTAssertNil(nilSeries.cpuPeak)

        // 4) Old samples (2 days ago) roll up into the 5-minute tier on prune, survive 7D retention, and age out under 1D retention.
        let twoDaysAgo = now.addingTimeInterval(-2 * 86_400)
        await reopened.record([
            StatsSample(containerID: "web-api", timestamp: twoDaysAgo, cpuPercent: 88, memoryUsageBytes: 210_000_000, numProcesses: 19)
        ], retention: .sevenDays, now: now)
        await reopened.applyRetention(.sevenDays, now: now)

        let afterTierCounts = await reopened.tierRowCounts()
        XCTAssertGreaterThan(afterTierCounts.m5, 0)
        let weekSeries = await reopened.query(containerID: "web-api", range: .sevenDays, now: now)
        XCTAssertEqual(weekSeries.cpuPeak, 88)
        XCTAssertTrue(weekSeries.hasGaps) // 2-day gap between twoDaysAgo and baseMinute
        XCTAssertTrue(weekSeries.points.count <= StatsTimeRange.sevenDays.maxPoints)

        // Switching to 1-day retention prunes the 2-day-old 5m bucket while keeping recent data.
        await reopened.applyRetention(.oneDay, now: now)
        let afterPruneCounts = await reopened.tierRowCounts()
        XCTAssertEqual(afterPruneCounts.m5, 0)
        let afterPrune7D = await reopened.query(containerID: "web-api", range: .sevenDays, now: now)
        XCTAssertLessThan(afterPrune7D.cpuPeak ?? 0, 80)
        XCTAssertFalse(afterPrune7D.isEmpty)

        // 5) Turning retention Off deletes all stored history across every tier and lookup table cleanly.
        await reopened.applyRetention(.off, now: now)
        let clearedCounts = await reopened.tierRowCounts()
        XCTAssertEqual(clearedCounts.raw, 0)
        XCTAssertEqual(clearedCounts.m1, 0)
        XCTAssertEqual(clearedCounts.m5, 0)
        XCTAssertEqual(clearedCounts.containers, 0)
        XCTAssertTrue(await reopened.query(containerID: "web-api", range: .oneHour, now: now).isEmpty)
        XCTAssertNil(await reopened.latestTimestamp(containerID: "web-api"))
        #endif
    }

    func testStatsHistoryReaderAndRuns() async throws {
        #if canImport(SQLite3)
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("arca-stats-reader-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }
        let dbURL = tempDir.appendingPathComponent("stats.sqlite")
        XCTAssertNil(StatsHistoryReader(url: dbURL))

        let now = Date(timeIntervalSince1970: 1_766_224_800)
        let oldRun = now.addingTimeInterval(-2 * 86_400), newRun = now.addingTimeInterval(-300)
        func batch(_ start: TimeInterval, memBase: UInt64) -> [StatsSample] {
            (0..<6).map { i in
                StatsSample(containerID: "web", timestamp: now.addingTimeInterval(start + Double(i) * 10), cpuPercent: 12.5,
                            memoryUsageBytes: memBase + UInt64(i) << 20, memoryLimitBytes: 1 << 30, networkRxBytes: UInt64(i) * 5_000,
                            numProcesses: 4)
            }
        }
        let db = StatsDatabase(url: dbURL, flushInterval: 60)
        // The earlier container named web, then the one created 5 minutes ago.
        await db.record(batch(-900, memBase: 400 << 20), runs: ["web": oldRun], retention: .sevenDays, now: now.addingTimeInterval(-840))
        await db.record(batch(-200, memBase: 100 << 20), runs: ["web": newRun], retention: .sevenDays, now: now.addingTimeInterval(-140))
        await db.flush(retention: .sevenDays, now: now)

        let reader = try XCTUnwrap(StatsHistoryReader(url: dbURL))
        XCTAssertEqual(reader.containerIDs(), ["web"])
        XCTAssertNil(reader.history(containerID: "db", from: now.addingTimeInterval(-3_600), until: now))
        let set = try XCTUnwrap(reader.history(containerID: "web", from: now.addingTimeInterval(-3_600), until: now))
        XCTAssertEqual(set.runs, [oldRun, newRun]); XCTAssertEqual(set.raw.count, 12); XCTAssertFalse(set.minute.isEmpty)
        XCTAssertEqual(set.lastSeen, now.addingTimeInterval(-150))
        XCTAssertEqual(set.raw[0].cpuPercent, 12.5)
        let window = (from: now.addingTimeInterval(-3_600), until: now)
        XCTAssertEqual(StatsQuery.window(set.finestRows(), from: window.from, until: window.until, runStart: set.runStart(.all)).count, 12)
        let latest = StatsQuery.window(set.finestRows(), from: window.from, until: window.until, runStart: set.runStart(.latest))
        XCTAssertEqual(latest.count, 6); XCTAssertEqual(latest.map(\.memMax).compactMap { $0 }.max(), (100 << 20) + (5 << 20))
        XCTAssertEqual(reader.memoryPeak(containerID: "web", since: now.addingTimeInterval(-7 * 86_400))?.peak, (400 << 20) + (5 << 20))
        XCTAssertEqual(reader.memoryPeak(containerID: "web", since: now.addingTimeInterval(-600))?.peak, (100 << 20) + (5 << 20))
        XCTAssertEqual(reader.memoryPeak(containerID: "web", since: now.addingTimeInterval(-600))?.limit, 1 << 30)
        XCTAssertNil(reader.memoryPeak(containerID: "web", since: now.addingTimeInterval(600)))

        // Retention drops runs older than it (here 1 day), but keeps each name's newest run.
        await db.record(batch(0, memBase: 100 << 20), runs: ["web": newRun], retention: .oneDay, now: now.addingTimeInterval(60))
        await db.applyRetention(.oneDay, now: now.addingTimeInterval(60))
        let pruned = try XCTUnwrap(StatsHistoryReader(url: dbURL)?.history(containerID: "web", from: window.from, until: now.addingTimeInterval(60)))
        XCTAssertEqual(pruned.runs, [newRun]); XCTAssertEqual(pruned.raw.count, 18)

        await db.clearAll()
        XCTAssertTrue(try XCTUnwrap(StatsHistoryReader(url: dbURL)).containerIDs().isEmpty)
        // After a clear, the next sample writes its run again.
        await db.record(batch(120, memBase: 100 << 20), runs: ["web": newRun], retention: .sevenDays, now: now.addingTimeInterval(200))
        await db.flush(retention: .sevenDays, now: now.addingTimeInterval(200))
        XCTAssertEqual(StatsHistoryReader(url: dbURL)?.history(containerID: "web", from: now, until: now.addingTimeInterval(300))?.runs, [newRun])

        // Once the app has closed the database (no -wal/-shm left), or for a copied file, a read-only connection
        // can't build the WAL index; the reader then opens it immutable instead of failing every statement.
        let closedURL = tempDir.appendingPathComponent("closed.sqlite"), copyURL = tempDir.appendingPathComponent("copy.sqlite")
        do {
            let closed = StatsDatabase(url: closedURL, flushInterval: 60)
            await closed.record(batch(0, memBase: 100 << 20), runs: ["web": newRun], retention: .sevenDays, now: now.addingTimeInterval(60))
            await closed.flush(retention: .sevenDays, now: now.addingTimeInterval(60))
            closed.flushSynchronouslyForTermination(retention: .sevenDays, now: now.addingTimeInterval(60))
        }
        try fm.copyItem(at: closedURL, to: copyURL)
        XCTAssertFalse(fm.fileExists(atPath: copyURL.path + "-shm"))
        let copied = try XCTUnwrap(try StatsHistoryReader.open(url: copyURL))
        XCTAssertEqual(copied.containerIDs(), ["web"])
        XCTAssertEqual(copied.history(containerID: "web", from: now.addingTimeInterval(-60), until: now.addingTimeInterval(120))?.raw.count, 6)
        XCTAssertEqual(StatsDatabase.lastActivity(url: copyURL).keys.sorted(), ["web"])
        XCTAssertNil(try StatsHistoryReader.open(url: tempDir.appendingPathComponent("none.sqlite")))
        let garbage = tempDir.appendingPathComponent("garbage.sqlite")
        try Data(repeating: 7, count: 4096).write(to: garbage)
        XCTAssertThrowsError(try StatsHistoryReader.open(url: garbage))
        #endif
    }

    /// The owner's database is v4 (app from PR #20 on): v5 must migrate it in place, keep every sample, bucket and
    /// event, and the read-only reader must work on both versions and while the app writes.
    func testStatsDatabaseV4ToV5Migration() async throws {
        #if canImport(SQLite3)
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("arca-v4-v5-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("stats.sqlite")
        let now = Date(timeIntervalSince1970: 1_766_224_800)
        let t = Int64(now.timeIntervalSince1970)

        var rawHandle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &rawHandle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        let handle = try XCTUnwrap(rawHandle)
        let bucketColumns = "container_key INTEGER NOT NULL, t INTEGER NOT NULL, samples INTEGER NOT NULL, cpu_avg_bp INTEGER, cpu_max_bp INTEGER, mem_avg INTEGER NOT NULL, mem_max INTEGER NOT NULL, mem_limit INTEGER, net_rx_bps INTEGER, net_tx_bps INTEGER, blk_read_bps INTEGER, blk_write_bps INTEGER, pids_avg INTEGER, pids_max INTEGER, PRIMARY KEY (container_key, t)"
        let v4SQL = """
        PRAGMA auto_vacuum = INCREMENTAL;
        PRAGMA journal_mode = WAL;
        CREATE TABLE stats_containers (id INTEGER PRIMARY KEY AUTOINCREMENT, container_id TEXT NOT NULL UNIQUE);
        CREATE TABLE stats_raw (container_key INTEGER NOT NULL, t INTEGER NOT NULL, cpu_bp INTEGER, mem_bytes INTEGER NOT NULL, mem_limit INTEGER, net_rx INTEGER, net_tx INTEGER, blk_read INTEGER, blk_write INTEGER, pids INTEGER, PRIMARY KEY (container_key, t)) WITHOUT ROWID;
        CREATE INDEX idx_stats_raw_t ON stats_raw (t);
        CREATE TABLE stats_1m (\(bucketColumns)) WITHOUT ROWID;
        CREATE INDEX idx_stats_1m_t ON stats_1m (t);
        CREATE TABLE stats_5m (\(bucketColumns)) WITHOUT ROWID;
        CREATE INDEX idx_stats_5m_t ON stats_5m (t);
        CREATE TABLE stats_events (container_key INTEGER NOT NULL, t INTEGER NOT NULL, kind INTEGER NOT NULL, val INTEGER, dur INTEGER, peak INTEGER, PRIMARY KEY (container_key, t, kind)) WITHOUT ROWID;
        CREATE INDEX idx_stats_events_t ON stats_events (t);
        INSERT INTO stats_containers (id, container_id) VALUES (1, 'web'), (2, 'gone');
        INSERT INTO stats_raw VALUES (1, \(t - 600), 2500, 104857600, 536870912, 10000, 5000, NULL, NULL, 8);
        INSERT INTO stats_1m VALUES (1, \(t - 7_200), 6, 2000, 3000, 100000000, 120000000, 536870912, 100, 50, NULL, NULL, 8, 9);
        INSERT INTO stats_5m VALUES (2, \(t - 3 * 86_400), 30, 1000, 4000, 200000000, 300000000, 536870912, NULL, NULL, NULL, NULL, 3, 4);
        INSERT INTO stats_events VALUES (2, \(t - 3 * 86_400), 1, NULL, NULL, NULL);
        PRAGMA user_version = 4;
        """
        XCTAssertEqual(sqlite3_exec(handle, v4SQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close_v2(handle)

        // A v4 file (an older Arca still running) reads without stats_runs.
        let v4Reader = try XCTUnwrap(StatsHistoryReader(url: dbURL))
        let before = try XCTUnwrap(v4Reader.history(containerID: "web", from: now.addingTimeInterval(-86_400), until: now))
        XCTAssertEqual(before.runs, []); XCTAssertEqual(before.raw.count, 1); XCTAssertEqual(before.minute.count, 1)

        // The app opens it, migrates to v5 and records, while that reader stays open.
        let db = StatsDatabase(url: dbURL, flushInterval: 60)
        let created = now.addingTimeInterval(-3_600)
        let sample = StatsSample(containerID: "web", timestamp: now.addingTimeInterval(-10), cpuPercent: 10,
                                 memoryUsageBytes: 110 << 20, memoryLimitBytes: 1 << 29, numProcesses: 8)
        await db.record([sample], runs: ["web": created], retention: .sevenDays, now: now)
        await db.flush(retention: .sevenDays, now: now)
        let counts = await db.tierRowCounts()
        XCTAssertEqual(counts.raw, 2); XCTAssertEqual(counts.m1, 2); XCTAssertEqual(counts.m5, 1); XCTAssertEqual(counts.containers, 2)
        let events = await db.eventRowCount()
        XCTAssertEqual(events, 1)

        var check: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &check, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(check, "PRAGMA user_version;", -1, &stmt, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW); XCTAssertEqual(sqlite3_column_int(stmt, 0), StatsDatabase.schemaVersion)
        sqlite3_finalize(stmt); sqlite3_close_v2(check)

        // The reader opened on v4 sees the new table and rows on its next read (WAL, no reopen).
        let after = try XCTUnwrap(v4Reader.history(containerID: "web", from: now.addingTimeInterval(-86_400), until: now))
        XCTAssertEqual(after.runs, [created]); XCTAssertEqual(after.raw.count, 2)
        // A deleted container's history stays until it expires.
        let gone = try XCTUnwrap(v4Reader.history(containerID: "gone", from: now.addingTimeInterval(-4 * 86_400), until: now))
        XCTAssertEqual(gone.fiveMinute.count, 1)
        #endif
    }

    func testStatsDatabaseSevenDaySizeProbe() async throws {
        #if canImport(SQLite3)
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("arca-stats-7d-probe-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("stats.sqlite")
        let db = StatsDatabase(url: dbURL, flushInterval: 60, maxBufferedSamples: 2_000)

        // Simulate 7 full days (168 hours = 604,800 samples at 1 s cadence) for one container
        // through the real batched flush + hourly 1m->5m rollup + prune + incremental_vacuum + WAL checkpoint path.
        let startEpoch: Int64 = 1_760_000_000 - (1_760_000_000 % 300) // 5-minute aligned
        let totalHours = 7 * 24
        var netRx: UInt64 = 0
        var netTx: UInt64 = 0
        var blkRead: UInt64 = 0
        var blkWrite: UInt64 = 0

        for hour in 0..<totalHours {
            // Flush in 10-minute (600-sample) batches, triggering hourly rollup+prune+incremental_vacuum each simulated hour.
            for chunk in 0..<6 {
                var batch: [StatsSample] = []
                batch.reserveCapacity(600)
                let baseSec = startEpoch + Int64(hour) * 3_600 + Int64(chunk) * 600
                for step in 0..<600 {
                    let sec = baseSec + Int64(step)
                    let idx = hour * 3_600 + chunk * 600 + step
                    let cpu = 18.5 + Double((idx * 17) % 65) + Double(idx % 9) * 0.25
                    let mem = UInt64(180_000_000 + ((idx * 131_071) % 90_000_000))
                    netRx &+= UInt64(4_000 + (idx % 23) * 400)
                    netTx &+= UInt64(1_500 + (idx % 19) * 200)
                    blkRead &+= UInt64(820 + (idx % 7) * 410)
                    blkWrite &+= UInt64(410 + (idx % 5) * 205)
                    let pids = UInt64(12 + (idx % 11))
                    batch.append(StatsSample(
                        containerID: "web-api",
                        timestamp: Date(timeIntervalSince1970: TimeInterval(sec)),
                        cpuPercent: cpu,
                        memoryUsageBytes: mem,
                        memoryLimitBytes: 536_870_912,
                        networkRxBytes: netRx,
                        networkTxBytes: netTx,
                        blockReadBytes: blkRead,
                        blockWriteBytes: blkWrite,
                        numProcesses: pids
                    ))
                }
                let batchNow = Date(timeIntervalSince1970: TimeInterval(baseSec + 599))
                await db.record(batch, retention: .sevenDays, now: batchNow)
                await db.flush(retention: .sevenDays, now: batchNow)
            }
        }

        let endDate = Date(timeIntervalSince1970: TimeInterval(startEpoch + Int64(totalHours) * 3_600))
        await db.applyRetention(.sevenDays, now: endDate)

        let counts = await db.tierRowCounts()
        let summary = await db.storageSummary()
        print("PROBE: 7d@1s (1 container, 604,800 samples) -> \(summary.label) (\(summary.sizeBytes) bytes; raw=\(counts.raw), 1m=\(counts.m1), 5m=\(counts.m5))")

        XCTAssertEqual(counts.containers, 1)
        XCTAssertTrue((86_300...86_500).contains(counts.raw))
        XCTAssertTrue((1_420...1_450).contains(counts.m1))
        XCTAssertTrue((1_720...1_740).contains(counts.m5))
        // 24 hours of 1 s samples plus the rollups: about 6 MB per container.
        XCTAssertLessThan(summary.sizeBytes, 7_000_000)

        // All four history ranges query cleanly across raw / 1m / 5m tiers with <= maxPoints and zero gaps.
        for range in StatsTimeRange.historyRanges {
            let series = await db.query(containerID: "web-api", range: range, now: endDate)
            XCTAssertFalse(series.isEmpty)
            XCTAssertTrue(series.points.count <= range.maxPoints)
            XCTAssertFalse(series.hasGaps)
        }
        #endif
    }

    func testVolumeUsageImageCatalogAndNetworkDetails() throws {
        // 1) Volume real allocated usage vs sparse capacity.
        let cap512GiB: Int64 = 512 * 1024 * 1024 * 1024
        let unknownUsed = VolumeRecord(name: "unreadable", source: "/does/not/exist/volume.img", capacityBytes: cap512GiB)
        XCTAssertNil(unknownUsed.usedBytes)
        XCTAssertEqual(unknownUsed.usedLabel, "—")
        XCTAssertEqual(unknownUsed.capacityLabel, VolumeRecord.formatCapacityBytes(cap512GiB))
        XCTAssertEqual(unknownUsed.usageSummary, "— of \(VolumeRecord.formatCapacityBytes(cap512GiB))")
        XCTAssertNil(unknownUsed.usageFraction)
        XCTAssertNil(VolumeRecord.allocatedBytes(atPath: "/does/not/exist/volume.img"))
        XCTAssertNil(VolumeRecord.allocatedBytes(atPath: ""))

        let knownUsed = VolumeRecord(name: "pgdata", source: "/vols/pgdata/volume.img", capacityBytes: cap512GiB, usedBytes: 1_200_000_000)
        XCTAssertEqual(knownUsed.usedLabel, VolumeRecord.formatUsedBytes(1_200_000_000))
        XCTAssertEqual(knownUsed.usageSummary, "\(VolumeRecord.formatUsedBytes(1_200_000_000)) of \(VolumeRecord.formatCapacityBytes(cap512GiB))")
        let frac = try XCTUnwrap(knownUsed.usageFraction)
        XCTAssertGreaterThan(frac, 0)
        XCTAssertLessThan(frac, 0.01)
        XCTAssertEqual(VolumeRecord.formatUsedBytes(0), "0 B")
        XCTAssertNil(VolumeRecord.totalUsedBytes(in: [unknownUsed]))
        XCTAssertEqual(VolumeRecord.totalUsedBytes(in: [unknownUsed, knownUsed]), 1_200_000_000)

        // Real empty 512 GiB volume: sizeInBytes 549755813888, allocated volume.img 37879808 bytes (~37.9 MB).
        let realEmptyVol = VolumeRecord(
            name: "arca-usage-probe", driver: "local", format: "ext4",
            source: "/Users/dev/Library/Application Support/com.apple.container/volumes/arca-usage-probe/volume.img",
            capacityBytes: 549_755_813_888, usedBytes: 37_879_808
        )
        XCTAssertEqual(realEmptyVol.usedLabel, "37.9 MB")
        XCTAssertEqual(realEmptyVol.capacityLabel, "512 GB")
        XCTAssertEqual(realEmptyVol.usageSummary, "37.9 MB of 512 GB")

        // Real file allocated size read on a temporary file (non-empty file allocates >= 1 block).
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("arca-vol-check-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let tempFile = tempDir.appendingPathComponent("volume.img")
        try Data(repeating: 0xAB, count: 16_384).write(to: tempFile)
        let alloc = try XCTUnwrap(VolumeRecord.allocatedBytes(atPath: tempFile.path))
        XCTAssertGreaterThan(alloc, 0)

        let populated = VolumeRecord.withAllocatedSizes([
            VolumeRecord(name: "a", source: tempFile.path, capacityBytes: cap512GiB),
            VolumeRecord(name: "b", source: "", capacityBytes: cap512GiB)
        ])
        XCTAssertEqual(populated[0].usedBytes, alloc)
        XCTAssertNil(populated[1].usedBytes)

        // 2) Active image catalog running/stopped states, builder, and k8s markers.
        let imgWeb = ImageRow(reference: "web-api:dev", repository: "web-api", tag: "dev", digest: "sha256:111", size: "182 MB")
        let imgStopped = ImageRow(reference: "redis:7", repository: "redis", tag: "7", digest: "sha256:222", size: "48 MB")
        let imgBuilder = ImageRow(reference: "ghcr.io/apple/container-builder-shim/builder:0.13.3", repository: "ghcr.io/apple/container-builder-shim/builder", tag: "0.13.3", digest: "sha256:333", size: "210 MB")
        let imgK8s = ImageRow(reference: "kindest/node:v1.32.2", repository: "kindest/node", tag: "v1.32.2", digest: "sha256:444", size: "1.0 GB")
        let imgUnused = ImageRow(reference: "alpine:3.21", repository: "alpine", tag: "3.21", digest: "sha256:555", size: "8 MB")

        var bldCtrDetails = ContainerDetails()
        bldCtrDetails.labels = ["com.apple.container.resource.role": "builder"]
        let containers = [
            ContainerRow(id: "web-1", name: "web-1", image: "web-api:dev", state: "running", status: "", ports: ""),
            ContainerRow(id: "web-2", name: "web-2", image: "web-api:dev", state: "stopped", status: "", ports: ""),
            ContainerRow(id: "cache-1", name: "cache-1", image: "redis:7", state: "stopped", status: "", ports: ""),
            ContainerRow(id: "cache-2", name: "cache-2", image: "redis:7", state: "unknown", status: "", ports: ""),
            ContainerRow(id: "buildkit", name: "buildkit", image: imgBuilder.reference, state: "running", status: "", ports: "", details: bldCtrDetails)
        ]
        let stoppedCluster = ClusterRecord(
            name: "dev", kubernetesVersion: "v1.32.2", state: .stopped,
            nodes: [.init(name: "dev", roles: ["control-plane"], state: "stopped")]
        )
        let runningBuilder = BuilderStatus(id: "buildkit", state: "running", image: imgBuilder.reference)
        let cat = SwitchboardImageCatalog.build(
            images: [imgWeb, imgStopped, imgBuilder, imgK8s, imgUnused],
            containers: containers,
            clusters: [stoppedCluster],
            builder: runningBuilder
        )
        XCTAssertEqual(cat.active.count, 4)
        XCTAssertEqual(cat.unused.map(\.reference), ["alpine:3.21"])

        let webEntry = try XCTUnwrap(cat.active.first { $0.image.reference == "web-api:dev" })
        XCTAssertEqual(webEntry.runningCount, 1); XCTAssertEqual(webEntry.containers.count, 2)
        XCTAssertTrue(webEntry.hasRunningUser); XCTAssertEqual(webEntry.chipLabel, "2"); XCTAssertTrue(webEntry.isNumericChip)
        XCTAssertEqual(webEntry.usageDetail, "web-1 (running), web-2 (stopped)")
        XCTAssertEqual(webEntry.usageAccessibilityLabel, "2 containers, 1 running")

        let stoppedEntry = try XCTUnwrap(cat.active.first { $0.image.reference == "redis:7" })
        XCTAssertEqual(stoppedEntry.runningCount, 0); XCTAssertEqual(stoppedEntry.containers.count, 2)
        XCTAssertFalse(stoppedEntry.hasRunningUser); XCTAssertEqual(stoppedEntry.chipLabel, "2")
        XCTAssertEqual(stoppedEntry.usageDetail, "cache-1 (stopped), cache-2 (unknown)")
        XCTAssertEqual(stoppedEntry.usageAccessibilityLabel, "2 containers, all stopped")

        let bldEntry = try XCTUnwrap(cat.active.first { $0.image.reference == imgBuilder.reference })
        XCTAssertTrue(bldEntry.usedByBuilder); XCTAssertTrue(bldEntry.hasRunningUser)
        XCTAssertEqual(bldEntry.chipLabel, "builder"); XCTAssertFalse(bldEntry.isNumericChip)
        XCTAssertEqual(bldEntry.usageDetail, "BuildKit builder (running)")
        XCTAssertEqual(bldEntry.usageAccessibilityLabel, "BuildKit builder, running")

        let k8sEntry = try XCTUnwrap(cat.active.first { $0.image.reference == imgK8s.reference })
        XCTAssertTrue(k8sEntry.usedByCluster); XCTAssertFalse(k8sEntry.hasRunningUser)
        XCTAssertEqual(k8sEntry.chipLabel, "k8s"); XCTAssertFalse(k8sEntry.isNumericChip)
        XCTAssertEqual(k8sEntry.usageAccessibilityLabel, "Kubernetes cluster, stopped")

        // Running cluster turns k8s chip green.
        let runningCluster = ClusterRecord(
            name: "dev", kubernetesVersion: "v1.32.2", state: .degraded,
            nodes: [
                .init(name: "dev", roles: ["control-plane"], state: "running"),
                .init(name: "dev-worker-1", roles: ["worker"], state: "stopped")
            ]
        )
        let catRunningK8s = SwitchboardImageCatalog.build(images: [imgK8s], containers: [], clusters: [runningCluster], builder: nil)
        XCTAssertEqual(catRunningK8s.active.first?.hasRunningUser, true)
        XCTAssertEqual(catRunningK8s.active.first?.usageAccessibilityLabel, "Kubernetes cluster, running")

        // When a stopped user container shares the builder image, LED and spoken label agree with the container chip.
        let stoppedOnBuilderImg = ContainerRow(id: "inspect-bld", name: "inspect-bld", image: imgBuilder.reference, state: "stopped", status: "", ports: "")
        let catMixedBuilder = SwitchboardImageCatalog.build(images: [imgBuilder], containers: [stoppedOnBuilderImg], clusters: [], builder: runningBuilder)
        let mixedEntry = try XCTUnwrap(catMixedBuilder.active.first)
        XCTAssertEqual(mixedEntry.chipLabel, "1")
        XCTAssertFalse(mixedEntry.hasRunningUser)
        XCTAssertEqual(mixedEntry.usageAccessibilityLabel, "1 container, stopped")
        // Directory path returns nil from allocatedBytes (regular files only).
        XCTAssertNil(VolumeRecord.allocatedBytes(atPath: tempDir.path))

        // 3) Network details JSON parsing (exact Apple Container 1.8.0 shape + options/edge cases) and IPv4 pool math.
        let realNetRow = #"[{"configuration":{"creationDate":"2026-12-17T07:29:24Z","labels":{"com.apple.container.resource.role":"builtin"},"mode":"nat","name":"default","options":{},"plugin":"container-network-vmnet"},"id":"default","status":{"ipv4Gateway":"192.168.64.1","ipv4Subnet":"192.168.64.0/24","ipv6Subnet":"fdab:b3e5:32b3:16a9::/64"}}]"#
        let realNets = try NetworkRecord.parseJSON(realNetRow)
        XCTAssertEqual(realNets.count, 1)
        let defNet = realNets[0]
        XCTAssertEqual(defNet.name, "default")
        XCTAssertEqual(defNet.mode, "nat")
        XCTAssertEqual(defNet.subnet, "192.168.64.0/24")
        XCTAssertEqual(defNet.gateway, "192.168.64.1")
        XCTAssertEqual(defNet.ipv6Subnet, "fdab:b3e5:32b3:16a9::/64")
        XCTAssertEqual(defNet.creationDate, ISO8601DateFormatter().date(from: "2026-12-17T07:29:24Z"))
        XCTAssertEqual(defNet.plugin, "container-network-vmnet")
        XCTAssertTrue(defNet.isBuiltin)
        XCTAssertEqual(defNet.labels, ["com.apple.container.resource.role": "builtin"])
        XCTAssertEqual(defNet.options, [:])
        XCTAssertEqual(defNet.usableIPv4Hosts, 252)
        XCTAssertEqual(defNet.ipPoolLabel(used: 4), "4/252 IPs")
        XCTAssertEqual(defNet.ipPoolFraction(used: 0), 0)

        // Options are `[String: String]` upstream (anything else is dropped), and fall back to configuration.subnet/subnetV6.
        let extraNetJSON = #"[{"configuration":{"mode":"none","name":"tiny","subnet":"10.10.0.0/30","subnetV6":"fd00:1::/64","options":{"enabled":true,"vlan":0,"mtu":"1500","vmnet":"shared"},"pluginInfo":{"plugin":"custom-plugin"}},"id":"tiny","status":{}}]"#
        let tinyNet = try XCTUnwrap(try NetworkRecord.parseJSON(extraNetJSON).first)
        XCTAssertEqual(tinyNet.mode, "none")
        XCTAssertEqual(tinyNet.subnet, "10.10.0.0/30")
        XCTAssertEqual(tinyNet.ipv6Subnet, "fd00:1::/64")
        XCTAssertEqual(tinyNet.plugin, "custom-plugin")
        XCTAssertFalse(tinyNet.isBuiltin)
        XCTAssertEqual(tinyNet.options, ["mtu": "1500", "vmnet": "shared"])
        // A /30 leaves the engine no container addresses (`upper - lower - 3` = 0), so no pool is shown.
        XCTAssertNil(tinyNet.usableIPv4Hosts)
        XCTAssertNil(tinyNet.ipPoolLabel(used: 0))

        XCTAssertEqual(NetworkRecord.usableIPv4Hosts(for: "10.0.0.0/29"), 4)
        XCTAssertEqual(NetworkRecord.usableIPv4Hosts(for: "172.16.0.0/16"), 65532)
        XCTAssertNil(NetworkRecord.usableIPv4Hosts(for: "0.0.0.0/0"))
        XCTAssertNil(NetworkRecord.usableIPv4Hosts(for: "192.168.64.0/31"))
        XCTAssertNil(NetworkRecord.usableIPv4Hosts(for: "192.168.64.1/32"))
        XCTAssertNil(NetworkRecord.usableIPv4Hosts(for: "192.168.64.0/33"))
        XCTAssertNil(NetworkRecord.usableIPv4Hosts(for: "192.168.64.0/+24"))
        XCTAssertNil(NetworkRecord.usableIPv4Hosts(for: "999.0.0.0/24"))
        XCTAssertNil(NetworkRecord.usableIPv4Hosts(for: "fdab::/64"))
        XCTAssertNil(NetworkRecord.usableIPv4Hosts(for: ""))

        // Leases: only running attachments hold an address; hidden cluster nodes in the subnet add theirs.
        let leaseCtrs = [
            ContainerRow(id: "a", name: "a", image: "x", state: "running", status: "", ports: ""),
            ContainerRow(id: "b", name: "b", image: "x", state: "stopped", status: "", ports: ""),
            ContainerRow(id: "c", name: "c", image: "x", state: "running", status: "", ports: "",
                         details: { var d = ContainerDetails(); d.networks = [.init(name: "backend", address: "192.168.65.2")]; return d }())
        ]
        let leaseCluster = ClusterRecord(
            name: "dev", kubernetesVersion: "v1.32.2", state: .degraded,
            nodes: [
                .init(name: "dev", roles: ["control-plane"], state: "running", addresses: ["192.168.64.7"]),
                .init(name: "dev-worker-1", roles: ["worker"], state: "stopped", addresses: ["192.168.64.8"]),
                .init(name: "dev-worker-2", roles: ["worker"], state: "running", addresses: ["192.168.65.9"])
            ]
        )
        XCTAssertEqual(defNet.ipv4LeaseCount(containers: leaseCtrs, clusters: [leaseCluster]), 2)
        XCTAssertEqual(defNet.ipv4LeaseCount(containers: leaseCtrs, clusters: []), 1)

        // Exact Apple Container 1.8.0 container network attachment shapes (with mtu and without mtu).
        let ctrNetJSON = #"""
        [
          {
            "configuration": {
              "id": "nox-soak-nox",
              "image": {"reference": "docker.io/library/nox-soak:latest"},
              "networks": [{"network": "default", "options": {"hostname": "nox-soak-nox", "mtu": 1280}}],
              "resources": {"cpus": 3, "memoryInBytes": 3221225472}
            },
            "status": {
              "state": "running",
              "networks": [{
                "hostname": "nox-soak-nox",
                "ipv4Address": "192.168.64.14/24",
                "ipv4Gateway": "192.168.64.1",
                "ipv6Address": "fdab:b3e5:32b3:16a9:f012:8ff:fede:fdeb/64",
                "macAddress": "f2:12:08:de:fd:eb",
                "mtu": 1280,
                "network": "default",
                "variant": "reserved"
              }]
            }
          },
          {
            "configuration": {
              "id": "buildkit",
              "image": {"reference": "ghcr.io/apple/container-builder-shim/builder:0.13.3"},
              "networks": [{"network": "default", "options": {"hostname": "buildkit"}}],
              "resources": {"cpus": 2, "memoryInBytes": 2147483648}
            },
            "status": {
              "state": "running",
              "networks": [{
                "hostname": "buildkit",
                "ipv4Address": "192.168.64.2/24",
                "ipv4Gateway": "192.168.64.1",
                "ipv6Address": "fdab:b3e5:32b3:16a9:f8bc:c5ff:fe1b:dbd4/64",
                "macAddress": "fa:bc:c5:1b:db:d4",
                "network": "default",
                "variant": "reserved"
              }]
            }
          }
        ]
        """#
        let parsedCtrs = try NativeParser.containers(ctrNetJSON)
        XCTAssertEqual(parsedCtrs.count, 2)
        let attWithMTU = try XCTUnwrap(parsedCtrs[0].details?.networks.first)
        XCTAssertEqual(attWithMTU.address, "192.168.64.14")
        XCTAssertEqual(attWithMTU.gateway, "192.168.64.1")
        XCTAssertEqual(attWithMTU.ipv6Address, "fdab:b3e5:32b3:16a9:f012:8ff:fede:fdeb")
        XCTAssertEqual(attWithMTU.macAddress, "f2:12:08:de:fd:eb")
        XCTAssertEqual(attWithMTU.hostname, "nox-soak-nox")
        XCTAssertEqual(attWithMTU.mtu, 1280)

        let attNoMTU = try XCTUnwrap(parsedCtrs[1].details?.networks.first)
        XCTAssertEqual(attNoMTU.address, "192.168.64.2")
        XCTAssertEqual(attNoMTU.macAddress, "fa:bc:c5:1b:db:d4")
        XCTAssertEqual(attNoMTU.hostname, "buildkit")
        XCTAssertNil(attNoMTU.mtu)
    }

    func testResourceEventDetectorEpisodesAndLifecycle() throws {
        var detector = ResourceEventDetector()
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)

        func makeCtr(id: String, state: String, started: Date?, cpus: Int = 2, memLimit: UInt64 = 1_000_000_000) -> ContainerRow {
            var d = ContainerDetails()
            d.started = started
            d.cpus = cpus
            d.memoryLimitBytes = memLimit
            return ContainerRow(id: id, name: id, image: "app:dev", state: state, status: "\(cpus) CPU", ports: "", details: d)
        }

        // 1) Initial seed does not emit spurious start for already-running containers.
        let initialEvents = detector.ingestContainerList([makeCtr(id: "api", state: "running", started: t0)], at: t0)
        XCTAssertTrue(initialEvents.isEmpty)

        // 2) Restart detected via new `startedDate` while still running.
        let t1 = t0.addingTimeInterval(60)
        let restartedByDate = detector.ingestContainerList([makeCtr(id: "api", state: "running", started: t1)], at: t1)
        XCTAssertEqual(restartedByDate.count, 1)
        XCTAssertEqual(restartedByDate[0].kind, .restarted)
        XCTAssertEqual(restartedByDate[0].timestamp, t1)

        func makeStat(
            id: String = "api",
            mem: UInt64 = 300_000_000,
            limit: UInt64 = 1_000_000_000,
            cpuUsec: UInt64,
            cpuUtil: Double,
            rx: UInt64 = 2_000,
            tx: UInt64 = 1_000,
            pids: UInt64 = 4
        ) throws -> ContainerStats {
            let json = """
            [{"id":"\(id)","memoryUsageBytes":\(mem),"memoryLimitBytes":\(limit),"cpuUsageUsec":\(cpuUsec),"cpuUtilization":\(cpuUtil),"networkRxBytes":\(rx),"networkTxBytes":\(tx),"numProcesses":\(pids)}]
            """
            return try NativeParser.stats(json)[0]
        }

        // 3) Restart detected via stats cumulative counter reset (cpuUsageUsec drops).
        let t2 = t1.addingTimeInterval(40)
        let stat1 = try makeStat(mem: 200_000_000, cpuUsec: 5_000_000, cpuUtil: 0.4, rx: 50_000, tx: 10_000)
        let evS1 = detector.ingestStats([stat1], cpuCoresByID: ["api": 2], memoryLimitByID: ["api": 1_000_000_000], at: t2)
        XCTAssertTrue(evS1.isEmpty)

        let t3 = t2.addingTimeInterval(10)
        let statReset = try makeStat(mem: 210_000_000, cpuUsec: 100_000, cpuUtil: 0.2, rx: 1_000, tx: 500)
        let evReset = detector.ingestStats([statReset], cpuCoresByID: ["api": 2], memoryLimitByID: ["api": 1_000_000_000], at: t3)
        XCTAssertEqual(evReset.count, 1)
        XCTAssertEqual(evReset[0].kind, .restarted)

        // Subsequent startedDate sync within 30 s deduplicates instead of double-emitting.
        let dupRestart = detector.ingestContainerList([makeCtr(id: "api", state: "running", started: t3)], at: t3.addingTimeInterval(5))
        XCTAssertTrue(dupRestart.isEmpty)

        // 4) CPU spike episode: 2 cores => 90% normalized is 180% total (cpuUtilization = 1.80).
        // Short 20 s spike must NOT emit (< 30 s).
        let tSpike0 = t3.addingTimeInterval(60)
        let hiCPU = try makeStat(cpuUsec: 200_000, cpuUtil: 1.90)
        let loCPU = try makeStat(cpuUsec: 300_000, cpuUtil: 0.50, rx: 2_500, tx: 1_200)
        XCTAssertTrue(detector.ingestStats([hiCPU], cpuCoresByID: ["api": 2], memoryLimitByID: [:], at: tSpike0).isEmpty)
        XCTAssertTrue(detector.ingestStats([hiCPU], cpuCoresByID: ["api": 2], memoryLimitByID: [:], at: tSpike0.addingTimeInterval(20)).isEmpty)
        XCTAssertTrue(detector.ingestStats([loCPU], cpuCoresByID: ["api": 2], memoryLimitByID: [:], at: tSpike0.addingTimeInterval(30)).isEmpty)

        // Sustained >= 30 s spike emits at 30 s, stays active during hysteresis (84% >= 80%), ends at 75% (< 80%).
        let tRealSpike = tSpike0.addingTimeInterval(50)
        var sHi = loCPU; sHi.cpuUsageUsec = 400_000; sHi.cpuUtilization = 1.92 // 96% of 2 cores
        XCTAssertTrue(detector.ingestStats([sHi], cpuCoresByID: ["api": 2], memoryLimitByID: [:], at: tRealSpike).isEmpty)
        sHi.cpuUsageUsec = 500_000; sHi.cpuUtilization = 1.96 // 98% of 2 cores
        XCTAssertTrue(detector.ingestStats([sHi], cpuCoresByID: ["api": 2], memoryLimitByID: [:], at: tRealSpike.addingTimeInterval(20)).isEmpty)
        sHi.cpuUsageUsec = 600_000; sHi.cpuUtilization = 1.84 // 92% of 2 cores
        let spikeEmit = detector.ingestStats([sHi], cpuCoresByID: ["api": 2], memoryLimitByID: [:], at: tRealSpike.addingTimeInterval(30))
        XCTAssertEqual(spikeEmit.count, 1)
        XCTAssertEqual(spikeEmit[0].kind, .cpuSpike)
        XCTAssertEqual(spikeEmit[0].timestamp, tRealSpike)
        XCTAssertEqual(spikeEmit[0].durationSeconds, 30)
        XCTAssertEqual(spikeEmit[0].peakValue, 9800)

        // Hysteresis: 84% normalized (1.68 on 2 cores) keeps episode open and extends duration to 40 s.
        sHi.cpuUsageUsec = 700_000; sHi.cpuUtilization = 1.68
        let spikeExtend = detector.ingestStats([sHi], cpuCoresByID: ["api": 2], memoryLimitByID: [:], at: tRealSpike.addingTimeInterval(40))
        XCTAssertEqual(spikeExtend.count, 1)
        XCTAssertEqual(spikeExtend[0].durationSeconds, 40)

        // Drops to 75% normalized (1.50 on 2 cores): closes episode at 50 s; subsequent low tick emits nothing.
        sHi.cpuUsageUsec = 800_000; sHi.cpuUtilization = 1.50
        let spikeClose = detector.ingestStats([sHi], cpuCoresByID: ["api": 2], memoryLimitByID: [:], at: tRealSpike.addingTimeInterval(50))
        XCTAssertEqual(spikeClose.count, 1)
        XCTAssertEqual(spikeClose[0].durationSeconds, 50)
        sHi.cpuUsageUsec = 900_000; sHi.cpuUtilization = 0.40
        XCTAssertTrue(detector.ingestStats([sHi], cpuCoresByID: ["api": 2], memoryLimitByID: [:], at: tRealSpike.addingTimeInterval(60)).isEmpty)

        // 5) Memory at limit episode (>= 95%, hysteresis clear < 90%).
        let tMem0 = tRealSpike.addingTimeInterval(90)
        var sMem = sHi; sMem.cpuUsageUsec = 1_000_000; sMem.memoryUsageBytes = 960_000_000
        let memStart = detector.ingestStats([sMem], cpuCoresByID: ["api": 2], memoryLimitByID: ["api": 1_000_000_000], at: tMem0)
        XCTAssertEqual(memStart.count, 1)
        XCTAssertEqual(memStart[0].kind, .memoryAtLimit)
        XCTAssertEqual(memStart[0].peakValue, 960_000_000)

        // 92% stays inside episode (hysteresis) and tracks peak.
        sMem.cpuUsageUsec = 1_100_000; sMem.memoryUsageBytes = 920_000_000
        let memMid = detector.ingestStats([sMem], cpuCoresByID: ["api": 2], memoryLimitByID: ["api": 1_000_000_000], at: tMem0.addingTimeInterval(20))
        XCTAssertEqual(memMid.count, 1)
        XCTAssertEqual(memMid[0].durationSeconds, 20)
        XCTAssertEqual(memMid[0].peakValue, 960_000_000)

        // 85% ends episode.
        sMem.cpuUsageUsec = 1_200_000; sMem.memoryUsageBytes = 850_000_000
        let memEnd = detector.ingestStats([sMem], cpuCoresByID: ["api": 2], memoryLimitByID: ["api": 1_000_000_000], at: tMem0.addingTimeInterval(30))
        XCTAssertEqual(memEnd.count, 1)
        XCTAssertEqual(memEnd[0].durationSeconds, 30)
        sMem.cpuUsageUsec = 1_300_000; sMem.memoryUsageBytes = 700_000_000
        XCTAssertTrue(detector.ingestStats([sMem], cpuCoresByID: ["api": 2], memoryLimitByID: ["api": 1_000_000_000], at: tMem0.addingTimeInterval(40)).isEmpty)

        // 6) Exit without code when container list transitions running -> stopped (no XPC reply).
        let tExit = tMem0.addingTimeInterval(60)
        let uncodedExit = detector.ingestContainerList([makeCtr(id: "api", state: "stopped", started: t3)], at: tExit)
        XCTAssertEqual(uncodedExit.count, 1)
        XCTAssertEqual(uncodedExit[0].kind, .exited)
        XCTAssertNil(uncodedExit[0].exitCode)

        // Late XPC exit reply upgrades the uncoded exit in place at the same timestamp.
        let upgradedEvents = detector.recordExit(containerID: "api", exitCode: 137, exitedAt: tExit.addingTimeInterval(2))
        XCTAssertEqual(upgradedEvents.count, 1)
        let upgraded = upgradedEvents[0]
        XCTAssertEqual(upgraded.kind, .exited)
        XCTAssertEqual(upgraded.exitCode, 137)
        XCTAssertEqual(upgraded.timestamp, tExit)

        // Restart container, then XPC exit arrives BEFORE container list transition: list must not duplicate exit.
        let tRestart2 = tExit.addingTimeInterval(40)
        let startedAgain = detector.ingestContainerList([makeCtr(id: "api", state: "running", started: tRestart2)], at: tRestart2)
        XCTAssertEqual(startedAgain.count, 1)
        // Zero memoryLimitBytes in stats must fall back to configured memoryLimitByID.
        let zeroLimitStat = try makeStat(mem: 970_000_000, limit: 0, cpuUsec: 50_000, cpuUtil: 0.2)
        let memFallback = detector.ingestStats([zeroLimitStat], cpuCoresByID: ["api": 2], memoryLimitByID: ["api": 1_000_000_000], at: tRestart2.addingTimeInterval(10))
        XCTAssertEqual(memFallback.count, 1)
        XCTAssertEqual(memFallback[0].kind, .memoryAtLimit)

        // XPC exit while a memory-at-limit episode is active returns both the finalized episode and the exit event.
        let tExit2 = tRestart2.addingTimeInterval(30)
        let xpcFirstEvents = detector.recordExit(containerID: "api", exitCode: 0, exitedAt: tExit2)
        XCTAssertEqual(xpcFirstEvents.count, 2)
        XCTAssertEqual(xpcFirstEvents[0].kind, .memoryAtLimit)
        XCTAssertEqual(xpcFirstEvents[1].kind, .exited)
        XCTAssertEqual(xpcFirstEvents[1].exitCode, 0)
        // A stale in-flight container list still reporting `running` with the same `startedDate` must NOT emit a fake restart.
        let staleRunning = detector.ingestContainerList([makeCtr(id: "api", state: "running", started: tRestart2)], at: tExit2.addingTimeInterval(1))
        XCTAssertTrue(staleRunning.isEmpty)
        let listAfterXPC = detector.ingestContainerList([makeCtr(id: "api", state: "stopped", started: tRestart2)], at: tExit2.addingTimeInterval(3))
        XCTAssertTrue(listAfterXPC.isEmpty)

        // Deleting container removes it; a subsequent late XPC exit must be ignored.
        _ = detector.ingestContainerList([], at: tExit2.addingTimeInterval(10))
        XCTAssertTrue(detector.recordExit(containerID: "api", exitCode: 137, exitedAt: tExit2.addingTimeInterval(12)).isEmpty)

        // Nearest event helper picks nearby point event or episode band.
        let bandEvent = ResourceEvent(containerID: "api", timestamp: tRealSpike, kind: .cpuSpike, durationSeconds: 50, peakValue: 9800)
        XCTAssertEqual(ResourceEvent.nearest(to: tRealSpike.addingTimeInterval(25), in: [bandEvent, upgraded], range: .oneHour)?.id, bandEvent.id)
        XCTAssertEqual(ResourceEvent.nearest(to: tExit.addingTimeInterval(5), in: [bandEvent, upgraded], range: .oneHour)?.id, upgraded.id)
    }

    func testResourceAlertEngineRulesCooldownAndArcaStop() throws {
        var engine = ResourceAlertEngine()
        let settings = ResourceAlertSettings() // 90% CPU/Mem for 300 s, restart loop & non-zero exit enabled
        let t0 = Date(timeIntervalSince1970: 1_760_100_000)

        var details = ContainerDetails()
        details.cpus = 2
        details.memoryLimitBytes = 1_000_000_000
        let apiRunning = ContainerRow(id: "api", name: "api", image: "app:dev", state: "running", status: "2 CPU", ports: "", details: details)
        let apiStopped = ContainerRow(id: "api", name: "api", image: "app:dev", state: "stopped", status: "2 CPU", ports: "", details: details)

        func makeStat(mem: UInt64 = 300_000_000, cpuUsec: UInt64, cpuUtil: Double) throws -> ContainerStats {
            let json = #"[{"id":"api","memoryUsageBytes":\#(mem),"memoryLimitBytes":1000000000,"cpuUsageUsec":\#(cpuUsec),"cpuUtilization":\#(cpuUtil),"numProcesses":4}]"#
            return try NativeParser.stats(json)[0]
        }

        // 1) CPU high sustained for 5 min (300 s), hysteresis clear at 80% (threshold - 10), and 30 min cooldown.
        for step in 0...30 {
            let ts = t0.addingTimeInterval(Double(step) * 10)
            let stat = try makeStat(cpuUsec: UInt64(step + 1) * 100_000, cpuUtil: 1.86)
            let res = engine.evaluateStats([stat], containers: [apiRunning], cpuCoresByID: ["api": 2], memoryLimitByID: ["api": 1_000_000_000], settings: settings, at: ts)
            if step < 30 {
                XCTAssertTrue(res.activeAlerts.isEmpty)
                XCTAssertTrue(res.newlyNotifiable.isEmpty)
            } else {
                XCTAssertEqual(res.activeAlerts.count, 1)
                XCTAssertEqual(res.activeAlerts[0].rule, .cpuHigh)
                XCTAssertEqual(res.newlyNotifiable.count, 1)
            }
        }

        // Hysteresis: 84% normalized (1.68 on 2 cores) keeps CPU alert active; 78% (1.56) clears it.
        let tHyst = t0.addingTimeInterval(310)
        let midCPU = try makeStat(cpuUsec: 5_000_000, cpuUtil: 1.68)
        let resHyst = engine.evaluateStats([midCPU], containers: [apiRunning], cpuCoresByID: ["api": 2], memoryLimitByID: ["api": 1_000_000_000], settings: settings, at: tHyst)
        XCTAssertEqual(resHyst.activeAlerts.count, 1)
        XCTAssertTrue(resHyst.newlyNotifiable.isEmpty)

        let lowCPU = try makeStat(cpuUsec: 5_100_000, cpuUtil: 1.56)
        let resClear = engine.evaluateStats([lowCPU], containers: [apiRunning], cpuCoresByID: ["api": 2], memoryLimitByID: ["api": 1_000_000_000], settings: settings, at: tHyst.addingTimeInterval(10))
        XCTAssertTrue(resClear.activeAlerts.isEmpty)

        // Cooldown: re-triggering CPU high 10 minutes later activates alert in UI, but suppresses notification (< 30 min cooldown).
        let tRetrigger = t0.addingTimeInterval(600)
        for step in 0...30 {
            let ts = tRetrigger.addingTimeInterval(Double(step) * 10)
            let stat = try makeStat(cpuUsec: 6_000_000 + UInt64(step) * 100_000, cpuUtil: 1.90)
            let res = engine.evaluateStats([stat], containers: [apiRunning], cpuCoresByID: ["api": 2], memoryLimitByID: ["api": 1_000_000_000], settings: settings, at: ts)
            if step == 30 {
                XCTAssertEqual(res.activeAlerts.count, 1)
                XCTAssertTrue(res.newlyNotifiable.isEmpty) // Blocked by 30-min cooldown
            }
        }

        // Clear, then re-trigger after 30-min cooldown expires (> 1800 s since t0+300): notifies again!
        _ = engine.evaluateStats([lowCPU], containers: [apiRunning], cpuCoresByID: ["api": 2], memoryLimitByID: ["api": 1_000_000_000], settings: settings, at: tRetrigger.addingTimeInterval(310))
        let tAfterCooldown = t0.addingTimeInterval(2_200)
        for step in 0...30 {
            let ts = tAfterCooldown.addingTimeInterval(Double(step) * 10)
            let stat = try makeStat(cpuUsec: 9_500_000 + UInt64(step) * 100_000, cpuUtil: 1.90)
            let res = engine.evaluateStats([stat], containers: [apiRunning], cpuCoresByID: ["api": 2], memoryLimitByID: ["api": 1_000_000_000], settings: settings, at: ts)
            if step == 30 {
                XCTAssertEqual(res.newlyNotifiable.count, 1)
            }
        }
        _ = engine.evaluateStats([lowCPU], containers: [apiRunning], cpuCoresByID: ["api": 2], memoryLimitByID: ["api": 1_000_000_000], settings: settings, at: tAfterCooldown.addingTimeInterval(310))

        // 2) Restart-loop window: 2 starts in 10 min do not alert; 3rd triggers; clears after 10 min window passes.
        let tLoop = tAfterCooldown.addingTimeInterval(400)
        let r1 = engine.evaluateEvents([ResourceEvent(containerID: "api", timestamp: tLoop, kind: .restarted)], containers: [apiRunning], settings: settings, at: tLoop)
        XCTAssertTrue(r1.activeAlerts.isEmpty)
        let r2 = engine.evaluateEvents([ResourceEvent(containerID: "api", timestamp: tLoop.addingTimeInterval(120), kind: .restarted)], containers: [apiRunning], settings: settings, at: tLoop.addingTimeInterval(120))
        XCTAssertTrue(r2.activeAlerts.isEmpty)
        let r3 = engine.evaluateEvents([ResourceEvent(containerID: "api", timestamp: tLoop.addingTimeInterval(240), kind: .restarted)], containers: [apiRunning], settings: settings, at: tLoop.addingTimeInterval(240))
        XCTAssertEqual(r3.activeAlerts.count, 1)
        XCTAssertEqual(r3.activeAlerts[0].rule, .restartLoop)
        XCTAssertEqual(r3.newlyNotifiable.count, 1)

        // After 10 min passes from first start, fewer than 3 remain in window -> restart loop clears.
        let rExpired = engine.evaluateEvents([], containers: [apiRunning], settings: settings, at: tLoop.addingTimeInterval(620))
        XCTAssertTrue(rExpired.activeAlerts.isEmpty)

        // 3) Unexpected non-zero exit alerts; exit 0 does not; Arca-issued stop suppresses alert.
        let tExit1 = tLoop.addingTimeInterval(700)
        let exitZero = engine.evaluateEvents([ResourceEvent(containerID: "api", timestamp: tExit1, kind: .exited, exitCode: 0)], containers: [apiStopped], settings: settings, at: tExit1)
        XCTAssertTrue(exitZero.activeAlerts.isEmpty)

        // Arca-issued stop does NOT alert even when container exits with 137 or 143.
        let tArcaStop = tExit1.addingTimeInterval(60)
        engine.markArcaIssuedStop(containerID: "api", at: tArcaStop)
        let arcaStopped = engine.evaluateEvents([ResourceEvent(containerID: "api", timestamp: tArcaStop.addingTimeInterval(2), kind: .exited, exitCode: 143)], containers: [apiStopped], settings: settings, at: tArcaStop.addingTimeInterval(2))
        XCTAssertTrue(arcaStopped.activeAlerts.isEmpty)
        XCTAssertTrue(arcaStopped.newlyNotifiable.isEmpty)

        // Unexpected crash (after grace window, no Arca stop) DOES alert.
        let tCrash = tArcaStop.addingTimeInterval(200)
        let crash = engine.evaluateEvents([ResourceEvent(containerID: "api", timestamp: tCrash, kind: .exited, exitCode: 137)], containers: [apiStopped], settings: settings, at: tCrash)
        XCTAssertEqual(crash.activeAlerts.count, 1)
        XCTAssertEqual(crash.activeAlerts[0].rule, .nonZeroExit)
        XCTAssertEqual(crash.newlyNotifiable.count, 1)

        // A stale pre-exit container list snapshot (startedDate < crash) must NOT wipe the fresh non-zero exit alert.
        var staleDetails = details; staleDetails.started = tCrash.addingTimeInterval(-30)
        let apiStaleRunning = ContainerRow(id: "api", name: "api", image: "app:dev", state: "running", status: "2 CPU", ports: "", details: staleDetails)
        let afterStalePoll = engine.evaluateEvents([], containers: [apiStaleRunning], settings: settings, at: tCrash.addingTimeInterval(1))
        XCTAssertEqual(afterStalePoll.activeAlerts.count, 1)
        XCTAssertEqual(afterStalePoll.activeAlerts[0].rule, .nonZeroExit)

        // A real restart (startedDate > crash) clears the non-zero exit alert.
        var freshDetails = details; freshDetails.started = tCrash.addingTimeInterval(10)
        let apiFreshRunning = ContainerRow(id: "api", name: "api", image: "app:dev", state: "running", status: "2 CPU", ports: "", details: freshDetails)
        let afterFreshStart = engine.evaluateEvents([], containers: [apiFreshRunning], settings: settings, at: tCrash.addingTimeInterval(11))
        XCTAssertTrue(afterFreshStart.activeAlerts.isEmpty)
        // Re-trigger crash alert on stopped container to test master-toggle clearing below.
        _ = engine.evaluateEvents([ResourceEvent(containerID: "api", timestamp: tCrash.addingTimeInterval(15), kind: .exited, exitCode: 137)], containers: [apiStopped], settings: settings, at: tCrash.addingTimeInterval(15))

        // Deleted container (not in `containers`) never generates a new alert; cluster nodes not in `containers` are skipped in evaluateStats.
        let deletedExit = engine.evaluateEvents([ResourceEvent(containerID: "deleted-ctr", timestamp: tCrash.addingTimeInterval(5), kind: .exited, exitCode: 137)], containers: [apiStopped], settings: settings, at: tCrash.addingTimeInterval(5))
        XCTAssertEqual(deletedExit.activeAlerts.map(\.containerID), ["api"])
        XCTAssertTrue(deletedExit.newlyNotifiable.isEmpty)

        let nodeStatJSON = #"[{"id":"cluster-node-1","memoryUsageBytes":950000000,"memoryLimitBytes":1000000000,"cpuUsageUsec":100000,"cpuUtilization":2.0,"numProcesses":10}]"#
        let nodeStat = try NativeParser.stats(nodeStatJSON)[0]
        let nodeEval = engine.evaluateStats([nodeStat], containers: [apiRunning], cpuCoresByID: ["cluster-node-1": 1], memoryLimitByID: [:], settings: ResourceAlertSettings(cpuDurationSeconds: 10, memoryDurationSeconds: 10), at: tCrash.addingTimeInterval(20))
        XCTAssertTrue(nodeEval.activeAlerts.allSatisfy { $0.containerID != "cluster-node-1" })

        // Starts Arca issued itself (Start / Restart pressed three times) never count as a restart loop;
        // the same three starts from outside Arca do.
        var startsEngine = ResourceAlertEngine()
        let tStarts = tCrash.addingTimeInterval(1_000)
        for step in 0..<3 {
            let ts = tStarts.addingTimeInterval(Double(step) * 60)
            startsEngine.markArcaIssuedStart(containerID: "api", at: ts.addingTimeInterval(-2))
            let res = startsEngine.evaluateEvents([ResourceEvent(containerID: "api", timestamp: ts, kind: .restarted)], containers: [apiRunning], settings: settings, at: ts)
            XCTAssertTrue(res.activeAlerts.isEmpty)
        }
        for step in 3..<6 {
            let ts = tStarts.addingTimeInterval(Double(step) * 60 + 200)
            let res = startsEngine.evaluateEvents([ResourceEvent(containerID: "api", timestamp: ts, kind: .restarted)], containers: [apiRunning], settings: settings, at: ts)
            XCTAssertEqual(res.activeAlerts.map(\.rule), step == 5 ? [.restartLoop] : [])
        }

        // Disabling master toggle clears active alerts immediately.
        var disabledSettings = settings
        disabledSettings.masterEnabled = false
        XCTAssertTrue(engine.applySettings(disabledSettings).isEmpty)
    }

    func testNetworkTrafficAggregationGapsAndMultiNetwork() throws {
        let now = Date(timeIntervalSince1970: 1_760_200_000)
        let start = now.addingTimeInterval(-3_600)

        func ctr(_ id: String, running: Bool, nets: [String]) -> ContainerRow {
            var d = ContainerDetails()
            d.networks = nets.map { ContainerDetails.Network(name: $0) }
            return ContainerRow(id: id, name: id, image: "app:dev", state: running ? "running" : "stopped", status: "1 CPU", ports: "", details: d)
        }

        // `shared` belongs to both `default` and `backend`; `job` is stopped but still a member of `default`.
        let shared = ctr("shared", running: true, nets: ["default", "backend"])
        let proxy = ctr("proxy", running: true, nets: ["default"])
        let stoppedJob = ctr("job", running: false, nets: ["default"])
        let db = ctr("db", running: true, nets: ["backend"])
        let allCtrs = [shared, proxy, stoppedJob, db]

        let defaultMembers = NetworkTrafficAggregator.members(of: "default", in: allCtrs)
        XCTAssertEqual(Set(defaultMembers.map(\.id)), Set(["shared", "proxy", "job"]))
        XCTAssertEqual(NetworkTrafficAggregator.networkCount(for: shared), 2)
        XCTAssertEqual(NetworkTrafficAggregator.networkCount(for: proxy), 1)

        // Build series with a clear 10-minute gap in the middle so gap segmentation & non-inflated byte integration are verified.
        func makeSeries(id: String, rx: Double, tx: Double, includeSecondHalf: Bool = true) -> StatsSeries {
            var pts: [StatsChartPoint] = []
            for i in 0..<6 {
                pts.append(StatsChartPoint(
                    timestamp: start.addingTimeInterval(Double(i) * 10),
                    memoryUsageBytes: 100,
                    networkRxRate: rx,
                    networkTxRate: tx
                ))
            }
            if includeSecondHalf {
                // Gap of 600 s (> 45 s 1H gap threshold)
                for i in 0..<6 {
                    pts.append(StatsChartPoint(
                        timestamp: start.addingTimeInterval(650 + Double(i) * 10),
                        memoryUsageBytes: 100,
                        networkRxRate: rx,
                        networkTxRate: tx
                    ))
                }
            }
            return StatsHistory.finalizeSeries(pts, range: .oneHour, startDate: start, endDate: now)
        }

        let memberSeries: [String: StatsSeries] = [
            "shared": makeSeries(id: "shared", rx: 20_000, tx: 10_000),
            "proxy": makeSeries(id: "proxy", rx: 5_000, tx: 2_000),
            "job": makeSeries(id: "job", rx: 1_000, tx: 500, includeSecondHalf: false)
        ]
        let liveRates: [String: (rx: Double?, tx: Double?)] = [
            "shared": (20_000, 10_000),
            "proxy": (5_000, 2_000),
            "job": (99_000, 99_000) // Stopped container must NOT contribute to live rate!
        ]

        let summary = NetworkTrafficAggregator.aggregate(
            networkName: "default",
            members: defaultMembers,
            memberSeries: memberSeries,
            liveRates: liveRates,
            range: .oneHour,
            startDate: start,
            endDate: now
        )

        // Live rate sums only running members (`shared` + `proxy`).
        XCTAssertEqual(summary.liveRxRate, 25_000)
        XCTAssertEqual(summary.liveTxRate, 12_000)

        // Gap preserved in aggregated series.
        XCTAssertTrue(summary.series.hasGaps)
        // First bucket sums all 3 members (20k + 5k + 1k = 26k rx); second-half bucket sums `shared` + `proxy` (25k rx).
        XCTAssertEqual(summary.series.points.first?.networkRxRate, 26_000)
        XCTAssertEqual(summary.series.points.last?.networkRxRate, 25_000)

        // Top talkers sorted descending by total bytes, and stopped member stays included with its historical bytes.
        XCTAssertEqual(summary.topTalkers.map(\.containerID), ["shared", "proxy", "job"])
        XCTAssertTrue(summary.topTalkers[0].isMultiNetwork)
        XCTAssertEqual(summary.topTalkers[0].sharedNetworksLabel, "shared by 2 networks")
        XCTAssertNotNil(summary.topTalkers[0].sharedNetworksTooltip)
        XCTAssertFalse(summary.topTalkers[1].isMultiNetwork)
        XCTAssertNil(summary.topTalkers[1].sharedNetworksLabel)
        // Integrated bytes for `shared`: 2 segments of 50 s each = 100 s * 20_000 B/s = 2_000_000 B (NOT 700 s across gap!).
        XCTAssertEqual(summary.topTalkers[0].rxBytes, 2_000_000)

        // Multi-network member also attributes fully to `backend`.
        let backendMembers = NetworkTrafficAggregator.members(of: "backend", in: allCtrs)
        let backendSummary = NetworkTrafficAggregator.aggregate(
            networkName: "backend",
            members: backendMembers,
            memberSeries: ["shared": memberSeries["shared"]!],
            liveRates: liveRates,
            range: .oneHour,
            startDate: start,
            endDate: now
        )
        XCTAssertEqual(backendSummary.topTalkers.first?.containerID, "shared")
        XCTAssertEqual(backendSummary.topTalkers.first?.rxBytes, 2_000_000)
        XCTAssertTrue(backendSummary.hasMultiNetworkMembers)

        // Column 01 header chip threshold (> 1 KB/s combined).
        XCTAssertNil(NetworkTrafficAggregator.headerRateChip(rxBytesPerSec: 500, txBytesPerSec: 524))
        let chip = try XCTUnwrap(NetworkTrafficAggregator.headerRateChip(rxBytesPerSec: 18_400, txBytesPerSec: 4_200))
        XCTAssertEqual(chip, "↓18K/s ↑4K/s")
    }

    func testXPCExitWaitReplyDecoding() throws {
        let fallbackNow = Date(timeIntervalSince1970: 1_760_300_000)
        let exactEpoch: Int64 = 1_760_299_500

        // 1) Normal int64 exitCode + XPC date nanoseconds.
        let ok0 = XPCExitWaitProtocol.decodeReply(
            containerID: "web",
            fields: XPCExitWaitReplyFields(exitCode: 0, exitedAtNanos: exactEpoch * 1_000_000_000),
            now: fallbackNow
        )
        switch ok0 {
        case .success(let res):
            XCTAssertEqual(res.containerID, "web")
            XCTAssertEqual(res.exitCode, 0)
            XCTAssertEqual(res.exitedAt, Date(timeIntervalSince1970: TimeInterval(exactEpoch)))
        case .failure(let err):
            XCTFail("Unexpected error: \(err)")
        }

        // 2) Non-zero exitCode 137 with missing exitedAt falls back to `now`.
        let ok137 = XPCExitWaitProtocol.decodeReply(
            containerID: "worker",
            fields: XPCExitWaitReplyFields(exitCode: 137),
            now: fallbackNow
        )
        switch ok137 {
        case .success(let res):
            XCTAssertEqual(res.exitCode, 137)
            XCTAssertEqual(res.exitedAt, fallbackNow)
        case .failure(let err):
            XCTFail("Unexpected error: \(err)")
        }

        // 3) Server error reply returns `.serverError`.
        let errRes = XPCExitWaitProtocol.decodeReply(
            containerID: "gone",
            fields: XPCExitWaitReplyFields(errorMessage: "container not found"),
            now: fallbackNow
        )
        XCTAssertEqual(errRes, .failure(.serverError("container not found")))

        // -1 is upstream's "no waiter" sentinel, not an exit: it must not be reported as one.
        let noWaiter = XPCExitWaitProtocol.decodeReply(
            containerID: "web",
            fields: XPCExitWaitReplyFields(exitCode: -1, exitedAtNanos: exactEpoch * 1_000_000_000),
            now: fallbackNow
        )
        if case .success = noWaiter { XCTFail("exitCode -1 must not decode as an exit") }

        // 4) Missing exitCode returns `.unknownShape`.
        let missingCode = XPCExitWaitProtocol.decodeReply(
            containerID: "bad",
            fields: XPCExitWaitReplyFields(),
            now: fallbackNow
        )
        if case .failure(.unknownShape) = missingCode { } else { XCTFail("Expected .unknownShape") }
    }

    func testBootLogTellsRequestedStopsFromFailures() throws {
        // Lines as Apple Container 1.8.0 writes them (kernel messages and execs in between).
        let boot = "[    0.123456] random: crng init done\n2026-12-24T17:06:10.100Z info vminitd: vminitd booting\n"
        func started(_ id: String) -> String { "2026-12-24T17:06:10.200Z info vminitd: id: \(id), pid: 128 started managed process\n" }
        func signal(_ id: String, _ number: Int) -> String { "2026-12-24T17:06:13.693Z info vminitd: id: \(id) sending signal \(number) to process 128\n" }
        func exit(_ id: String, _ code: Int) -> String {
            "2026-12-24T17:06:14.684Z info vminitd: id: \(id), status: \(code) managed process exit\n"
                + "2026-12-24T17:06:14.684Z info vminitd: id: \(id) closing relay for StandardIO stdout\n"
                + "[   25.024856] EXT4-fs (vdb): unmounting filesystem 9b7b62ff-68b6-4c8e-b39d-5413dd2d0b9d.\n"
        }
        func requested(_ log: String, _ id: String, code: Int32, stopSignal: String = "") -> Bool {
            BootLog.isRequestedStop(signals: BootLog.engineSignals(in: log, containerID: id), exitCode: code, stopSignal: stopSignal)
        }
        let run = boot + started("web")

        // The builder exits with 1 on every `builder stop`.
        let builder = boot + started("buildkit") + signal("buildkit", 15) + exit("buildkit", 1)
        XCTAssertEqual(BootLog.engineSignals(in: builder, containerID: "buildkit"), [15])
        XCTAssertTrue(requested(builder, "buildkit", code: 1))
        // A stop that ran into its timeout, and `kill` / `delete --force`.
        XCTAssertEqual(BootLog.engineSignals(in: run + signal("web", 15) + signal("web", 9) + exit("web", 137), containerID: "web"), [15, 9])
        XCTAssertTrue(requested(run + signal("web", 9) + exit("web", 137), "web", code: 137))

        // Its own failure and an out-of-memory kill leave no signal line.
        XCTAssertFalse(requested(run + exit("web", 3), "web", code: 3))
        let oom = "[    0.566011] Memory cgroup out of memory: Killed process 128 (tail) total-vm:262788kB\n"
        XCTAssertFalse(requested(run + oom + exit("web", 137), "web", code: 137))
        XCTAssertFalse(requested("", "web", code: 1))

        // Signals to execs and to containers whose name only starts the same don't count.
        XCTAssertFalse(requested(run + signal("41e1084a-3050-481f-8730-2a07411968a3", 15) + signal("web-2", 15) + exit("web", 1), "web", code: 1))

        // Every start is appended: a stop of an earlier run doesn't excuse a later failure, with or without the start lines.
        let stopped = run + signal("web", 15) + exit("web", 1)
        XCTAssertFalse(requested(stopped + run + exit("web", 1), "web", code: 1))
        XCTAssertFalse(requested(stopped + boot + exit("web", 1), "web", code: 1))
        XCTAssertFalse(requested(stopped + started("web") + exit("web", 1), "web", code: 1))
        XCTAssertEqual(BootLog.engineSignals(in: stopped + signal("web", 9) + exit("web", 137), containerID: "web"), [9])

        // SIGHUP is "reload" for many programs: it counts only when it ended the container or is the stop signal.
        let reload = run + signal("web", 1)
        XCTAssertFalse(requested(reload + exit("web", 3), "web", code: 3))
        XCTAssertTrue(requested(reload + exit("web", 129), "web", code: 129))
        XCTAssertTrue(requested(reload + exit("web", 3), "web", code: 3, stopSignal: "SIGHUP"))
        XCTAssertTrue(BootLog.isRequestedStop(signals: [37], exitCode: 1, stopSignal: "SIGRTMIN+3"))
        XCTAssertTrue(BootLog.isRequestedStop(signals: [3], exitCode: 1, stopSignal: "quit"))
        XCTAssertFalse(BootLog.isRequestedStop(signals: [3], exitCode: 1))

        // Only the end of a long log is read, and a handle opened before the file is deleted (`--rm`) still reads it.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("arca-boot-log-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = URL(fileURLWithPath: BootLog.path(appRoot: root.path, id: "web"))
        XCTAssertEqual(file.path, root.path + "/containers/web/vminitd.log")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(String(repeating: oom, count: 6_000).utf8).write(to: file)
        let handle = try FileHandle(forReadingFrom: file)
        let writer = try FileHandle(forWritingTo: file)
        try writer.seekToEnd()
        try writer.write(contentsOf: Data(stopped.utf8))
        try writer.close()
        try FileManager.default.removeItem(at: root)
        let tail = BootLog.tail(handle)
        XCTAssertEqual(tail.utf8.count, Int(BootLog.tailBytes))
        XCTAssertEqual(BootLog.engineSignals(in: tail, containerID: "web"), [15])

        // The alert engine: the same exit alerts unless it was asked for.
        let row = ContainerRow(id: "buildkit", name: "buildkit", image: "builder:0.13.3", state: "stopped", status: "", ports: "")
        let now = Date(timeIntervalSince1970: 1_766_560_000)
        let events = [ResourceEvent(containerID: "buildkit", timestamp: now, kind: .exited, exitCode: 1)]
        var engine = ResourceAlertEngine()
        let asked = engine.evaluateEvents(events, containers: [row], settings: ResourceAlertSettings(), requestedStops: ["buildkit"], at: now)
        XCTAssertTrue(asked.activeAlerts.isEmpty && asked.newlyNotifiable.isEmpty)
        let failed = engine.evaluateEvents(events, containers: [row], settings: ResourceAlertSettings(), at: now)
        XCTAssertEqual(failed.activeAlerts.map(\.rule), [.nonZeroExit])

        let listed = #"[{"configuration":{"id":"wrt","image":{"reference":"wrt:latest"},"stopSignal":"SIGHUP"},"id":"wrt","status":{"state":"running"}}]"#
        XCTAssertEqual(try NativeParser.containers(listed).first?.details?.stopSignal, "SIGHUP")
    }

    func testStatsDatabaseEventsMigrationRetentionAndClear() async throws {
        #if canImport(SQLite3)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("arca-events-db-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("stats.sqlite")

        let now = Date(timeIntervalSince1970: 1_760_400_000)
        let sampleTime = Int64(now.addingTimeInterval(-300).timeIntervalSince1970)

        // 1) Seed a genuine v3 database directly with SQLite3 and verify in-place migration to v4 preserves samples.
        var rawHandle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &rawHandle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        let handle = try XCTUnwrap(rawHandle)
        let v3SQL = """
        PRAGMA auto_vacuum = INCREMENTAL;
        PRAGMA journal_mode = WAL;
        CREATE TABLE stats_containers (id INTEGER PRIMARY KEY AUTOINCREMENT, container_id TEXT NOT NULL UNIQUE);
        CREATE TABLE stats_raw (container_key INTEGER NOT NULL, t INTEGER NOT NULL, cpu_bp INTEGER, mem_bytes INTEGER NOT NULL, mem_limit INTEGER, net_rx INTEGER, net_tx INTEGER, blk_read INTEGER, blk_write INTEGER, pids INTEGER, PRIMARY KEY (container_key, t)) WITHOUT ROWID;
        CREATE TABLE stats_1m (container_key INTEGER NOT NULL, t INTEGER NOT NULL, samples INTEGER NOT NULL, cpu_avg_bp INTEGER, cpu_max_bp INTEGER, mem_avg INTEGER NOT NULL, mem_max INTEGER NOT NULL, mem_limit INTEGER, net_rx_bps INTEGER, net_tx_bps INTEGER, blk_read_bps INTEGER, blk_write_bps INTEGER, pids_avg INTEGER, pids_max INTEGER, PRIMARY KEY (container_key, t)) WITHOUT ROWID;
        CREATE TABLE stats_5m (container_key INTEGER NOT NULL, t INTEGER NOT NULL, samples INTEGER NOT NULL, cpu_avg_bp INTEGER, cpu_max_bp INTEGER, mem_avg INTEGER NOT NULL, mem_max INTEGER NOT NULL, mem_limit INTEGER, net_rx_bps INTEGER, net_tx_bps INTEGER, blk_read_bps INTEGER, blk_write_bps INTEGER, pids_avg INTEGER, pids_max INTEGER, PRIMARY KEY (container_key, t)) WITHOUT ROWID;
        INSERT INTO stats_containers (id, container_id) VALUES (1, 'legacy-ctr');
        INSERT INTO stats_raw (container_key, t, cpu_bp, mem_bytes, mem_limit, net_rx, net_tx, blk_read, blk_write, pids) VALUES (1, \(sampleTime), 2500, 104857600, 536870912, 10000, 5000, NULL, NULL, 8);
        PRAGMA user_version = 3;
        """
        XCTAssertEqual(sqlite3_exec(handle, v3SQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close_v2(handle)

        let db = StatsDatabase(url: dbURL, flushInterval: 600)
        let migratedSeries = await db.query(containerID: "legacy-ctr", range: .oneHour, now: now)
        XCTAssertEqual(migratedSeries.points.count, 1)
        XCTAssertEqual(migratedSeries.points[0].memoryUsageBytes, 104_857_600)

        // 2) Record events (old > 2d, recent exit without code, recent cpuSpike, recent memAtLimit), verify buffered read + flush round-trip.
        let oldEvent = ResourceEvent(containerID: "legacy-ctr", timestamp: now.addingTimeInterval(-2 * 86_400), kind: .started)
        let recentExitUncoded = ResourceEvent(containerID: "legacy-ctr", timestamp: now.addingTimeInterval(-600), kind: .exited, exitCode: nil)
        let recentSpike = ResourceEvent(containerID: "legacy-ctr", timestamp: now.addingTimeInterval(-400), kind: .cpuSpike, durationSeconds: 90, peakValue: 9550)
        let recentMem = ResourceEvent(containerID: "legacy-ctr", timestamp: now.addingTimeInterval(-200), kind: .memoryAtLimit, durationSeconds: 60, peakValue: 510_000_000)

        await db.recordEvents([oldEvent, recentExitUncoded, recentSpike, recentMem], retention: .sevenDays, now: now)
        // Buffered read before flush returns recent events immediately.
        let bufferedEvents = await db.queryEvents(containerID: "legacy-ctr", from: now.addingTimeInterval(-3_600), to: now)
        XCTAssertEqual(bufferedEvents.count, 3)

        // In-place upgrade of uncoded exit with exitCode 137 at the exact same timestamp.
        let upgradedExit = ResourceEvent(containerID: "legacy-ctr", timestamp: recentExitUncoded.timestamp, kind: .exited, exitCode: 137)
        await db.recordEvents([upgradedExit], retention: .sevenDays, now: now)
        await db.flush(retention: .sevenDays, now: now)
        XCTAssertEqual(await db.eventRowCount(), 4)

        let persistedEvents = await db.queryEvents(containerID: "legacy-ctr", from: now.addingTimeInterval(-3_600), to: now)
        XCTAssertEqual(persistedEvents.count, 3)
        XCTAssertEqual(persistedEvents[0].kind, .exited)
        XCTAssertEqual(persistedEvents[0].exitCode, 137)
        XCTAssertEqual(persistedEvents[1].kind, .cpuSpike)
        XCTAssertEqual(persistedEvents[1].durationSeconds, 90)
        XCTAssertEqual(persistedEvents[1].peakValue, 9550)
        XCTAssertEqual(persistedEvents[2].kind, .memoryAtLimit)
        XCTAssertEqual(persistedEvents[2].peakValue, 510_000_000)

        // 3) Multi-container query returns series per container in one call.
        let multi = await db.queryMultiple(containerIDs: ["legacy-ctr", "missing-ctr"], range: .oneHour, now: now)
        XCTAssertEqual(multi["legacy-ctr"]?.points.count, 1)
        XCTAssertEqual(multi["missing-ctr"]?.points.count, 0)

        // 4) Retention pruning removes events older than 1 day while keeping recent events.
        await db.applyRetention(.oneDay, now: now)
        XCTAssertEqual(await db.eventRowCount(), 3)

        // 5) Clear removes all events and samples.
        await db.clearAll()
        XCTAssertEqual(await db.eventRowCount(), 0)
        let afterClear = await db.queryEvents(containerID: "legacy-ctr", from: now.addingTimeInterval(-3_600), to: now)
        XCTAssertTrue(afterClear.isEmpty)
        #endif
    }

    func testDiskOverviewAndScanner() throws {
        // 1. NativeParser.images populates sizeBytes and ImageRow.isDangling distinguishes untagged refs.
        let parsedImgs = try NativeParser.images(#"""
        [
          {"configuration":{"name":"web-api:dev","descriptor":{"digest":"sha256:111"}},"variants":[{"platform":{"os":"linux","architecture":"arm64"},"size":182000000}]},
          {"configuration":{"name":"web-api@sha256:7c90e1f4ab21","descriptor":{"digest":"sha256:7c90e1f4ab21"}},"variants":[{"platform":{"os":"linux","architecture":"arm64"},"size":176000000}]}
        ]
        """#)
        XCTAssertEqual(parsedImgs[0].sizeBytes, 182_000_000)
        XCTAssertFalse(parsedImgs[0].isDangling)
        XCTAssertEqual(parsedImgs[1].sizeBytes, 176_000_000)
        XCTAssertTrue(parsedImgs[1].isDangling)

        // 2. Full DiskOverview math: corrected reclaimable, builder excluded from containers, machines/nodes protected.
        var webDetails = ContainerDetails()
        webDetails.mounts = [.init(kind: "volume", source: "pgdata", destination: "/data", readOnly: false)]
        var builderCtrDetails = ContainerDetails()
        builderCtrDetails.labels = ["com.apple.container.resource.role": "builder"]

        let containers: [ContainerRow] = [
            ContainerRow(id: "web", name: "web", image: "web-api:dev", state: "running", status: "2 CPU", ports: "", details: webDetails),
            ContainerRow(id: "job-old", name: "job-old", image: "web-api:dev", state: "stopped", status: "1 CPU", ports: ""),
            ContainerRow(id: "job-seed", name: "job-seed", image: "postgres:17", state: "stopped", status: "1 CPU", ports: ""),
            ContainerRow(id: "broken", name: "broken", image: "web-api:dev", state: "unknown", status: "1 CPU", ports: ""),
            // Even if the builder appears in the container list (stopped), it must be excluded from user containers.
            ContainerRow(id: "buildkit", name: "buildkit", image: "ghcr.io/apple/container-builder-shim/builder:0.13.3", state: "stopped", status: "2 CPU", ports: "", details: builderCtrDetails)
        ]
        let volumes: [VolumeRecord] = [
            VolumeRecord(name: "pgdata", driver: "local", usedBytes: 1_200_000_000),
            VolumeRecord(name: "scratch-a", driver: "local", usedBytes: 600_000_000),
            VolumeRecord(name: "scratch-b", driver: "local", usedBytes: 40_000_000)
        ]
        let images: [ImageRow] = [
            ImageRow(reference: "web-api:dev", repository: "web-api", tag: "dev", digest: "sha256:111", size: "182 MB", sizeBytes: 182_000_000),
            ImageRow(reference: "postgres:17", repository: "postgres", tag: "17", digest: "sha256:222", size: "438 MB", sizeBytes: 438_000_000),
            ImageRow(reference: "ghcr.io/apple/container-builder-shim/builder:0.13.3", repository: "ghcr.io/apple/container-builder-shim/builder", tag: "0.13.3", digest: "sha256:333", size: "260 MB", sizeBytes: 260_000_000),
            ImageRow(reference: "kindest/node:v1.32.2", repository: "kindest/node", tag: "v1.32.2", digest: "sha256:444", size: "1.02 GB", sizeBytes: 1_020_000_000),
            ImageRow(reference: "golang:1.23", repository: "golang", tag: "1.23", digest: "sha256:555", size: "812 MB", sizeBytes: 812_000_000),
            ImageRow(reference: "web-api@sha256:7c90e1f4ab21", repository: "web-api", tag: "<none>", digest: "sha256:7c90e1f4ab21", size: "176 MB", sizeBytes: 176_000_000)
        ]
        let clusters: [ClusterRecord] = [
            ClusterRecord(name: "dev-k8s", kubernetesVersion: "v1.32.2", state: .degraded, nodes: [
                .init(name: "dev-k8s", roles: ["control-plane"], state: "running"),
                .init(name: "dev-k8s-worker-1", roles: ["worker"], state: "stopped")
            ])
        ]
        let machines: [MachineRecord] = [
            MachineRecord(name: "ubuntu-dev", state: "stopped")
        ]
        let builder = BuilderStatus(id: "buildkit", state: "stopped", image: "ghcr.io/apple/container-builder-shim/builder:0.13.3")
        let bundleSizes: [String: Int64] = [
            "web": 200_000_000,
            "job-old": 150_000_000,
            "job-seed": 50_000_000,
            "broken": 90_000_000,
            "buildkit": 1_800_000_000,
            "dev-k8s": 400_000_000,
            "dev-k8s-worker-1": 300_000_000,
            "ubuntu-dev": 250_000_000
        ]
        // df overstates containers.reclaimable because buildkit, dev-k8s-worker-1, ubuntu-dev, and broken are non-running.
        let df = SystemDiskUsage(
            containers: .init(total: 8, active: 2, sizeInBytes: 3_240_000_000, reclaimable: 2_640_000_000),
            images: .init(total: 6, active: 4, sizeInBytes: 2_600_000_000, reclaimable: 900_000_000),
            volumes: .init(total: 3, active: 1, sizeInBytes: 1_840_000_000, reclaimable: 640_000_000)
        )
        let host = HostDiskCapacity(availableBytes: 182_000_000_000, totalBytes: 994_000_000_000)

        let overview = DiskOverview.build(
            diskUsage: df,
            containers: containers,
            volumes: volumes,
            images: images,
            clusters: clusters,
            machines: machines,
            builder: builder,
            bundleSizes: bundleSizes,
            hostDisk: host
        )

        // Images use df totals (shared layers) while per-item states split in-use, unused, and dangling.
        // Dangling images stay out of per-item `image delete` selection and are removed by `image prune`.
        XCTAssertEqual(overview.images.totalBytes, 2_600_000_000)
        XCTAssertEqual(overview.images.reclaimableBytes, 900_000_000)
        XCTAssertEqual(overview.images.inUseBytes, 1_700_000_000)
        XCTAssertEqual(overview.images.danglingItems.map(\.id), ["web-api@sha256:7c90e1f4ab21"])
        XCTAssertEqual(overview.images.reclaimableItems.map(\.id), ["golang:1.23", "web-api@sha256:7c90e1f4ab21"])
        XCTAssertEqual(overview.images.selectableItems.map(\.id), ["golang:1.23"])
        // Sorted by size descending.
        XCTAssertEqual(overview.images.items.first?.id, "kindest/node:v1.32.2")

        // The images service's figure for what the cleanup frees replaces df's (which counts the hidden init image),
        // never above df's.
        func imagesReclaimable(_ freed: Int64?) -> DiskOverview.CategoryBreakdown {
            DiskOverview.build(diskUsage: df, containers: containers, volumes: volumes, images: images, clusters: clusters,
                               machines: machines, builder: builder, bundleSizes: bundleSizes, imagesFreedByCleanup: freed).images
        }
        XCTAssertEqual(imagesReclaimable(600_000_000).reclaimableBytes, 600_000_000)
        XCTAssertEqual(imagesReclaimable(600_000_000).inUseBytes, 2_000_000_000)
        XCTAssertEqual(imagesReclaimable(5_000_000_000).reclaimableBytes, 900_000_000)
        XCTAssertEqual(imagesReclaimable(nil).reclaimableBytes, 900_000_000)

        // Kept references for that question: listed images matched to the store by index digest; hidden images stay.
        let stored = try XPCImageReclaimProtocol.decodeDescriptions(Data(#"""
        [{"reference": "docker.io/library/postgres:16", "descriptor": {"digest": "sha256:aa", "size": 1}},
         {"reference": "docker.io/library/golang:1.23", "descriptor": {"digest": "sha256:bb", "size": 1}},
         {"reference": "docker.io/library/golang:latest", "descriptor": {"digest": "sha256:bb", "size": 1}},
         {"reference": "docker.io/library/redis:7", "descriptor": {"digest": "sha256:cc", "size": 1}},
         {"reference": "ghcr.io/apple/containerization/vminit:0.30.0", "descriptor": {"digest": "sha256:dd", "size": 1}}]
        """#.utf8))
        XCTAssertEqual(stored.count, 5)
        let listed = [
            ImageRow(reference: "postgres:16", repository: "postgres", tag: "16", digest: "sha256:aa", size: ""),
            ImageRow(reference: "golang:1.23", repository: "golang", tag: "1.23", digest: "sha256:bb", size: ""),
            ImageRow(reference: "golang:latest", repository: "golang", tag: "latest", digest: "sha256:bb", size: ""),
            ImageRow(reference: "redis:7", repository: "redis", tag: "7", digest: "sha256:cc", size: "")
        ]
        XCTAssertEqual(
            XPCImageReclaimProtocol.keptReferences(stored: stored, listed: listed, deleted: ["golang:1.23", "redis:7"]),
            ["docker.io/library/postgres:16", "docker.io/library/golang:1.23", "docker.io/library/golang:latest",
             "ghcr.io/apple/containerization/vminit:0.30.0"]
        )
        XCTAssertThrowsError(try XPCImageReclaimProtocol.decodeDescriptions(Data(#"[{"reference": "x"}]"#.utf8)))

        // Volumes use exact per-volume allocated sizes.
        XCTAssertEqual(overview.volumes.totalBytes, 1_840_000_000)
        XCTAssertEqual(overview.volumes.reclaimableBytes, 640_000_000)
        XCTAssertEqual(overview.volumes.inUseBytes, 1_200_000_000)
        XCTAssertEqual(overview.volumes.selectableItems.map(\.id), ["scratch-a", "scratch-b"])

        // Containers: ONLY user containers (buildkit excluded); ONLY stopped user containers reclaimable (`broken` protected).
        XCTAssertEqual(overview.containers.items.map(\.id), ["web", "job-old", "broken", "job-seed"])
        XCTAssertEqual(overview.containers.totalBytes, 490_000_000)
        XCTAssertEqual(overview.containers.reclaimableBytes, 200_000_000)
        XCTAssertEqual(overview.containers.inUseBytes, 290_000_000)
        XCTAssertEqual(overview.containers.selectableItems.map(\.id), ["job-old", "job-seed"])
        XCTAssertFalse(overview.containers.items.contains { $0.id == "buildkit" })

        // Build cache: separated into its own 1.8 GB category.
        XCTAssertEqual(overview.buildCache.totalBytes, 1_800_000_000)
        XCTAssertEqual(overview.buildCache.reclaimableBytes, 1_800_000_000)
        XCTAssertEqual(overview.buildCache.items.count, 1)
        XCTAssertEqual(overview.buildCache.items[0].state, .buildCache(running: false))

        // Machines & cluster nodes: read-only, never reclaimable even when stopped.
        XCTAssertEqual(overview.machinesAndNodes.totalBytes, 950_000_000)
        XCTAssertEqual(overview.machinesAndNodes.inUseBytes, 950_000_000)
        XCTAssertEqual(overview.machinesAndNodes.reclaimableBytes, 0)
        XCTAssertTrue(overview.machinesAndNodes.selectableItems.isEmpty)
        XCTAssertNil(overview.wholeCategoryArguments(for: .machinesAndNodes))
        XCTAssertNil(overview.selectedDeleteArguments(in: .machinesAndNodes, selectedIDs: ["dev-k8s-worker-1", "ubuntu-dev"]))

        // A machine's disk lives in `<appRoot>/plugin-state/machine-apiserver/machines/<name>`; while it runs, its container bundle is `<name>-<6 hex>`.
        XCTAssertEqual(DiskOverview.machineName(ofBundle: "ubuntu-dev-3f9a1c"), "ubuntu-dev")
        XCTAssertNil(DiskOverview.machineName(ofBundle: "ubuntu-dev"))
        XCTAssertNil(DiskOverview.machineName(ofBundle: "vm-a1b2c3d4"))
        XCTAssertNil(DiskOverview.machineName(ofBundle: "web-3F9A1C"))
        let machineDisks = DiskOverview.build(
            diskUsage: nil, containers: [], volumes: [], images: [], clusters: [],
            machines: [MachineRecord(name: "ubuntu-dev", state: "running"), MachineRecord(name: "arm", state: "stopped")],
            builder: nil, bundleSizes: ["ubuntu-dev-3f9a1c": 200_000_000, "other-bundle": 5_000_000],
            machineSizes: ["ubuntu-dev": 6_000_000_000, "arm": 1_000_000_000, "unlisted": 300_000_000]
        )
        let machineItems = Dictionary(uniqueKeysWithValues: machineDisks.machinesAndNodes.items.map { ($0.id, $0) })
        XCTAssertEqual(Set(machineItems.keys), ["ubuntu-dev", "arm", "unlisted", "other-bundle"])
        XCTAssertEqual(machineItems["ubuntu-dev"]?.bytes, 6_200_000_000)
        XCTAssertEqual(machineItems["ubuntu-dev"]?.state, .protected("Linux machine · running"))
        XCTAssertEqual(machineItems["arm"]?.bytes, 1_000_000_000)
        XCTAssertEqual(machineItems["unlisted"]?.state, .protected("Linux machine"))
        XCTAssertEqual(machineDisks.machinesAndNodes.totalBytes, 7_505_000_000)
        XCTAssertEqual(machineDisks.machinesAndNodes.items.first?.id, "ubuntu-dev")
        // The scanner reads both folders.
        let scanRoot = FileManager.default.temporaryDirectory.appendingPathComponent("arca-scan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scanRoot) }
        for folder in ["containers/web", "\(DiskStorageScanner.machinesPath)/ubuntu-dev", "machines/stray"] {
            let dir = scanRoot.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 64 * 1024).write(to: dir.appendingPathComponent("disk.img"))
        }
        let machineScan = DiskStorageScanner.scan(appRoot: scanRoot.path)
        XCTAssertEqual(Array(machineScan.bundleSizes.keys), ["web"])
        XCTAssertEqual(Array(machineScan.machineSizes.keys), ["ubuntu-dev"])
        XCTAssertTrue((machineScan.machineSizes["ubuntu-dev"] ?? 0) >= 64 * 1024)

        // Overall totals: total = all 5 categories; reclaimable = images + volumes + stopped user containers (NOT builder, NOT nodes/VMs).
        XCTAssertEqual(overview.totalBytes, 2_600_000_000 + 1_840_000_000 + 490_000_000 + 1_800_000_000 + 950_000_000)
        XCTAssertEqual(overview.reclaimableBytes, 900_000_000 + 640_000_000 + 200_000_000)
        XCTAssertEqual(overview.hostDisk, host)

        // 3. Exact argv builders: selection ignores protected & dangling items; containers delete by ID, never `prune`; safe prune never touches builder.
        XCTAssertEqual(
            overview.selectedDeleteArguments(in: .images, selectedIDs: ["web-api:dev", "golang:1.23", "web-api@sha256:7c90e1f4ab21"]),
            ["image", "delete", "golang:1.23"]
        )
        XCTAssertEqual(
            overview.selectedDeleteArguments(in: .volumes, selectedIDs: ["pgdata", "scratch-b"]),
            ["volume", "delete", "scratch-b"]
        )
        XCTAssertEqual(
            overview.selectedDeleteArguments(in: .containers, selectedIDs: ["web", "broken", "buildkit", "job-seed", "job-old"]),
            ["delete", "job-old", "job-seed"]
        )
        XCTAssertEqual(overview.selectedBytes(in: .containers, selectedIDs: ["web", "job-seed"]), 50_000_000)
        XCTAssertEqual(overview.wholeCategoryArguments(for: .containers), ["delete", "job-old", "job-seed"])
        XCTAssertEqual(overview.wholeCategoryArguments(for: .images), ["image", "prune"])
        // "Remove all unused" deletes the listed unused tags, then prunes; never `image prune --all` (deletes vminit).
        XCTAssertEqual(overview.unusedImageCommands(), [["image", "delete", "golang:1.23"], ["image", "prune"]])
        XCTAssertEqual(overview.wholeCategoryArguments(for: .volumes), ["volume", "prune"])
        XCTAssertEqual(overview.wholeCategoryArguments(for: .buildCache), ["builder", "delete", "--force"])

        let safeCommands = overview.safePruneCommands()
        // Never `image prune --all`: in 1.8.0 it also deletes the hidden init (vminit) image and, with no builder
        // container, the builder image. Listed unused refs go to `image delete` (which skips infra images), then
        // `image prune` clears dangling images and orphaned blobs.
        XCTAssertEqual(safeCommands, [
            ["delete", "job-old", "job-seed"],
            ["volume", "prune"],
            ["image", "delete", "golang:1.23", "postgres:17"],
            ["image", "prune"]
        ])
        XCTAssertFalse(safeCommands.contains(where: { $0.contains("--all") }))
        XCTAssertFalse(safeCommands.contains(["prune"]))
        XCTAssertFalse(safeCommands.contains(where: { $0.first == "builder" }))

        // 4. Fallback to df when per-bundle sizes are missing.
        let fallback = DiskOverview.build(
            diskUsage: df,
            containers: [ContainerRow(id: "web", name: "web", image: "web-api:dev", state: "running", status: "", ports: "")],
            volumes: [],
            images: [],
            clusters: [],
            machines: [],
            builder: nil,
            bundleSizes: [:]
        )
        // All known user containers are running -> containers reclaimable is 0 (no false df overcounting).
        XCTAssertEqual(fallback.containers.reclaimableBytes, 0)
        XCTAssertEqual(fallback.volumes.reclaimableBytes, 640_000_000)
        XCTAssertEqual(fallback.images.reclaimableBytes, 900_000_000)

        // Empty user containers + stopped builder/machine with missing bundleSizes must not claim df.containers.reclaimable.
        let builderOnlyFallback = DiskOverview.build(
            diskUsage: df,
            containers: [],
            volumes: [],
            images: [],
            clusters: [],
            machines: [MachineRecord(name: "ubuntu-dev", state: "stopped")],
            builder: builder,
            bundleSizes: [:]
        )
        XCTAssertEqual(builderOnlyFallback.containers.reclaimableBytes, 0)
        XCTAssertFalse(builderOnlyFallback.containers.reclaimableSizeUnknown)

        // Stopped user container + stopped builder with missing bundleSizes marks size unknown instead of overstating with df.
        let contaminatedFallback = DiskOverview.build(
            diskUsage: df,
            containers: [ContainerRow(id: "job-old", name: "job-old", image: "web-api:dev", state: "stopped", status: "", ports: "")],
            volumes: [],
            images: [],
            clusters: [],
            machines: [],
            builder: builder,
            bundleSizes: [:]
        )
        XCTAssertEqual(contaminatedFallback.containers.reclaimableBytes, 0)
        XCTAssertTrue(contaminatedFallback.containers.reclaimableSizeUnknown)

        // Stopped user container with running builder (no other stopped bundles) cleanly uses df.containers.reclaimable.
        let cleanFallbackDF = SystemDiskUsage(containers: .init(total: 2, active: 1, sizeInBytes: 900_000_000, reclaimable: 120_000_000))
        let cleanFallback = DiskOverview.build(
            diskUsage: cleanFallbackDF,
            containers: [ContainerRow(id: "job-old", name: "job-old", image: "web-api:dev", state: "stopped", status: "", ports: "")],
            volumes: [],
            images: [],
            clusters: [],
            machines: [],
            builder: BuilderStatus(id: "buildkit", state: "running"),
            bundleSizes: [:]
        )
        XCTAssertEqual(cleanFallback.containers.reclaimableBytes, 120_000_000)
        XCTAssertFalse(cleanFallback.containers.reclaimableSizeUnknown)

        // Stopped user container holding exclusive volume/image surfaces them for Prune all safe confirmation.
        var exclusiveDetails = ContainerDetails()
        exclusiveDetails.mounts = [.init(kind: "volume", source: "solo-vol", destination: "/data", readOnly: false)]
        let exclusiveOverview = DiskOverview.build(
            diskUsage: nil,
            containers: [ContainerRow(id: "old-job", name: "old-job", image: "solo-img:1", state: "stopped", status: "", ports: "", details: exclusiveDetails)],
            volumes: [VolumeRecord(name: "solo-vol", driver: "local", usedBytes: 300_000_000)],
            images: [ImageRow(reference: "solo-img:1", repository: "solo-img", tag: "1", digest: "sha256:999", size: "200 MB", sizeBytes: 200_000_000)],
            clusters: [],
            machines: [],
            builder: nil,
            bundleSizes: ["old-job": 50_000_000]
        )
        XCTAssertEqual(exclusiveOverview.volumesFreedByDeletingStoppedContainers.map(\.name), ["solo-vol"])
        XCTAssertEqual(exclusiveOverview.imagesFreedByDeletingStoppedContainers.map(\.name), ["solo-img:1"])
        XCTAssertEqual(exclusiveOverview.safePruneCommands(), [["delete", "old-job"], ["volume", "prune"], ["image", "delete", "solo-img:1"], ["image", "prune"]])

        // Machine and cluster-node containers carry `com.apple.container.plugin`, not a resource role; never user containers.
        var machinePluginDetails = ContainerDetails()
        machinePluginDetails.labels = ["com.apple.container.plugin": "machine"]
        var clusterPluginDetails = ContainerDetails()
        clusterPluginDetails.labels = ["com.apple.container.plugin": "cluster"]
        let pluginOverview = DiskOverview.build(
            diskUsage: nil,
            containers: [
                ContainerRow(id: "vm-a1b2c3d4", name: "vm-a1b2c3d4", image: "ubuntu:24.04", state: "stopped", status: "", ports: "", details: machinePluginDetails),
                ContainerRow(id: "kind-worker-9", name: "kind-worker-9", image: "kindest/node:v1.32.2", state: "stopped", status: "", ports: "", details: clusterPluginDetails)
            ],
            volumes: [],
            images: [],
            clusters: [],
            machines: [],
            builder: nil,
            bundleSizes: ["vm-a1b2c3d4": 10_000_000, "kind-worker-9": 20_000_000]
        )
        XCTAssertTrue(pluginOverview.containers.items.isEmpty)
        XCTAssertNil(pluginOverview.wholeCategoryArguments(for: .containers))
        XCTAssertEqual(Set(pluginOverview.machinesAndNodes.items.map(\.id)), ["vm-a1b2c3d4", "kind-worker-9"])

        // Real Mac shape: df reports 6 images / 12.53 GB / 11.86 GB reclaimable while image list hides 2 infra images and shows 4 (~3 GB).
        let realShapeDF = SystemDiskUsage(
            containers: .init(total: 4, active: 4, sizeInBytes: 3_627_368_448, reclaimable: 0),
            images: .init(total: 6, active: 2, sizeInBytes: 12_532_826_112, reclaimable: 11_855_360_000),
            volumes: .init(total: 0, active: 0, sizeInBytes: 0, reclaimable: 0)
        )
        let realShapeOverview = DiskOverview.build(
            diskUsage: realShapeDF,
            containers: [
                ContainerRow(id: "nox-soak-mihomo", name: "nox-soak-mihomo", image: "docker.io/library/nox-soak:latest", state: "running", status: "", ports: ""),
                ContainerRow(id: "buildkit", name: "buildkit", image: "ghcr.io/apple/container-builder-shim/builder:0.13.3", state: "running", status: "", ports: "", details: builderCtrDetails)
            ],
            volumes: [],
            images: [
                ImageRow(reference: "docker.io/library/nox-soak:latest", repository: "docker.io/library/nox-soak", tag: "latest", digest: "sha256:aaa", size: "48.6 MB", sizeBytes: 48_612_429),
                ImageRow(reference: "docker.io/library/rust:1-bookworm", repository: "docker.io/library/rust", tag: "1-bookworm", digest: "sha256:bbb", size: "2.93 GB", sizeBytes: 2_931_440_989),
                ImageRow(reference: "docker.io/library/debian:bookworm-slim", repository: "docker.io/library/debian", tag: "bookworm-slim", digest: "sha256:ccc", size: "28.2 MB", sizeBytes: 28_155_624),
                ImageRow(reference: "docker.io/library/alpine:3.21", repository: "docker.io/library/alpine", tag: "3.21", digest: "sha256:ddd", size: "7.6 MB", sizeBytes: 7_603_114)
            ],
            clusters: [],
            machines: [],
            builder: BuilderStatus(id: "buildkit", state: "running", image: "ghcr.io/apple/container-builder-shim/builder:0.13.3"),
            bundleSizes: ["nox-soak-mihomo": 829_000_000, "buildkit": 826_000_000]
        )
        XCTAssertEqual(realShapeOverview.containers.items.map(\.id), ["nox-soak-mihomo"])
        XCTAssertEqual(realShapeOverview.buildCache.totalBytes, 826_000_000)
        XCTAssertEqual(realShapeOverview.reclaimableBytes, 11_855_360_000)
        XCTAssertNotNil(realShapeOverview.imagesUnlistedNote)
        XCTAssertTrue(realShapeOverview.imagesUnlistedNote?.contains("orphaned blobs") == true)
        XCTAssertTrue(realShapeOverview.imagesUnlistedNote?.contains("2 system images") == true)

        // Normalized stacked bar widths never overflow totalWidth even with tiny segments at compact 120 pt width.
        let compactWidths = DiskOverview.normalizedSegmentWidths(
            values: [5_000_000_000, 1_000, 500, 200, 100, 50, 2_000_000_000],
            totalWidth: 120,
            spacing: 1,
            minWidth: 3
        )
        XCTAssertEqual(compactWidths.count, 7)
        XCTAssertTrue(compactWidths.allSatisfy { $0 >= 3.0 - 0.001 })
        let totalOccupied = compactWidths.reduce(0, +) + 6.0
        XCTAssertTrue(abs(totalOccupied - 120.0) < 0.01)

        // 5. Item list truncation.
        XCTAssertEqual(DiskOverview.formatItemList(["a", "b", "c", "d", "e", "f"], limit: 4), "a, b, c, d, and 2 more")

        // 6. ⌘K `disk` / `disk usage` / `system df` open Disk mode; `container disk` stays raw CLI.
        let ctx = SwitchboardCommandParser.Context()
        XCTAssertEqual(SwitchboardCommandParser.parse("disk", context: ctx)?.action, .openDisk)
        XCTAssertEqual(SwitchboardCommandParser.parse("disk usage", context: ctx)?.action, .openDisk)
        XCTAssertEqual(SwitchboardCommandParser.parse("system df", context: ctx)?.action, .openDisk)
        XCTAssertEqual(SwitchboardCommandParser.parse("container system df", context: ctx)?.action, .openDisk)
        XCTAssertEqual(SwitchboardCommandParser.parse("container disk", context: ctx)?.action, .rawCLI(arguments: ["disk"]))

        // 7. Real filesystem scan of `<appRoot>/containers/*`.
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("arca-disk-scan-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let bundleA = tempRoot.appendingPathComponent("containers/alpha", isDirectory: true)
        let bundleB = tempRoot.appendingPathComponent("containers/buildkit/nested", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bundleB, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 16_384).write(to: bundleA.appendingPathComponent("rootfs.img"))
        try Data(repeating: 0x42, count: 32_768).write(to: bundleB.appendingPathComponent("cache.bin"))

        let scanned = DiskStorageScanner.scan(appRoot: tempRoot.path)
        XCTAssertGreaterThan(scanned.bundleSizes["alpha"] ?? 0, 0)
        XCTAssertGreaterThan(scanned.bundleSizes["buildkit"] ?? 0, 0)
        // Deep nested subtrees past maxDepth are skipped so a bundle walk stays bounded.
        let deepDir = bundleA.appendingPathComponent("a/b/c/d/e", isDirectory: true)
        try FileManager.default.createDirectory(at: deepDir, withIntermediateDirectories: true)
        try Data(repeating: 0x43, count: 65_536).write(to: deepDir.appendingPathComponent("too-deep.bin"))
        let boundedSize = DiskStorageScanner.bundleAllocatedBytes(at: bundleA, maxDepth: 2)
        XCTAssertEqual(boundedSize, scanned.bundleSizes["alpha"])
        #if canImport(Darwin)
        XCTAssertNotNil(scanned.hostDisk)
        XCTAssertGreaterThan(scanned.hostDisk?.totalBytes ?? 0, 0)
        #endif
    }

    func testDeckTabsCloseWhenResourcesAreGone() {
        // 1) Inventory: unknown lists and singleton targets never count as gone; images match docker.io spellings.
        let empty = SwitchboardInventory()
        for target: SwitchboardResourceID in [.engine, .builder, .dns, .registry(""), .container("a"), .volume("v"), .machine("m")] {
            XCTAssertNil(empty.contains(target))
        }
        let inv = SwitchboardInventory(
            containers: ["web"], images: ["docker.io/library/postgres:17"], hasUnusedImages: false,
            networks: ["default"], volumes: ["pgdata"], clusters: ["dev": ["dev-control-plane", "dev-worker-1"]],
            machines: ["ubuntu"], registries: ["ghcr.io"]
        )
        XCTAssertEqual(inv.contains(.container("web")), true)
        XCTAssertEqual(inv.contains(.container("gone")), false)
        XCTAssertEqual(inv.contains(.image("postgres:17")), true)
        XCTAssertEqual(inv.contains(.image("postgres:16")), false)
        XCTAssertEqual(inv.contains(.unusedImages), false)
        XCTAssertEqual(inv.contains(.network("backend")), false)
        XCTAssertEqual(inv.contains(.volume("pgdata")), true)
        XCTAssertEqual(inv.contains(.cluster("dev")), true)
        XCTAssertEqual(inv.contains(.clusterNode(cluster: "dev", node: "dev-worker-1")), true)
        XCTAssertEqual(inv.contains(.clusterNode(cluster: "dev", node: "dev-worker-2")), false)
        XCTAssertEqual(inv.contains(.clusterNode(cluster: "prod", node: "prod-control-plane")), false)
        XCTAssertEqual(inv.contains(.machine("fedora")), false)
        XCTAssertEqual(inv.contains(.registry("ghcr.io")), true)
        XCTAssertEqual(inv.contains(.registry("docker.io")), false)
        XCTAssertNil(inv.contains(.registry("")))
        XCTAssertNil(inv.contains(.engine))

        // 2) Merging keeps lists the newer pass did not read.
        let merged = inv.merging(SwitchboardInventory(containers: []))
        XCTAssertEqual(merged.contains(.container("web")), false)
        XCTAssertEqual(merged.contains(.volume("pgdata")), true)

        // 3) Tracker: a resource seen since pinning closes on the first read without it; failed reads and
        //    resources that are only stopped (still listed) never close anything.
        var tracker = SwitchboardDeckTabTracker()
        let tabs: [SwitchboardResourceID] = [.container("web"), .container("db"), .volume("pgdata"), .engine]
        XCTAssertEqual(tracker.gone(among: tabs, in: SwitchboardInventory(containers: ["web", "db"], volumes: ["pgdata"])), [])
        XCTAssertEqual(tracker.gone(among: tabs, in: SwitchboardInventory()), [])
        XCTAssertEqual(tracker.gone(among: tabs, in: SwitchboardInventory(volumes: ["pgdata"])), [])
        XCTAssertEqual(tracker.gone(among: tabs, in: SwitchboardInventory(containers: ["web"], volumes: [])), [.container("db"), .volume("pgdata")])

        // 4) A resource never listed since pinning (an old Changes entry, a create not listed yet) needs two reads in a row.
        tracker.reset(.container("new"))
        let withNew: [SwitchboardResourceID] = [.container("new"), .container("web")]
        XCTAssertEqual(tracker.gone(among: withNew, in: SwitchboardInventory(containers: ["web"])), [])
        XCTAssertEqual(tracker.gone(among: withNew, in: SwitchboardInventory()), [])
        XCTAssertEqual(tracker.gone(among: withNew, in: SwitchboardInventory(containers: ["web"])), [.container("new")])
        tracker.reset(.container("late"))
        let withLate: [SwitchboardResourceID] = [.container("late")]
        XCTAssertEqual(tracker.gone(among: withLate, in: SwitchboardInventory(containers: [])), [])
        XCTAssertEqual(tracker.gone(among: withLate, in: SwitchboardInventory(containers: ["late"])), [])
        XCTAssertEqual(tracker.gone(among: withLate, in: SwitchboardInventory(containers: [])), [.container("late")])

        // 5) Re-pinning forgets an earlier sighting, so a re-created name gets the unseen grace again.
        tracker.reset(.container("web"))
        XCTAssertEqual(tracker.gone(among: [.container("web")], in: SwitchboardInventory(containers: ["web"])), [])
        tracker.reset(.container("web"))
        XCTAssertEqual(tracker.gone(among: [.container("web")], in: SwitchboardInventory(containers: [])), [])

        // 6) Closing: the active tab hands over to its right neighbour, else the left one, else the engine tab.
        let row: [SwitchboardResourceID] = [.container("a"), .container("b"), .container("c"), .engine]
        var next = SwitchboardDeckTabs.close([.container("b")], pinned: row, active: .container("b"))
        XCTAssertEqual(next.pinned, [.container("a"), .container("c"), .engine]); XCTAssertEqual(next.active, .container("c"))
        next = SwitchboardDeckTabs.close([.container("b"), .container("c"), .engine], pinned: row, active: .container("b"))
        XCTAssertEqual(next.pinned, [.container("a")]); XCTAssertEqual(next.active, .container("a"))
        next = SwitchboardDeckTabs.close([.container("a")], pinned: row, active: .container("c"))
        XCTAssertEqual(next.pinned, [.container("b"), .container("c"), .engine]); XCTAssertEqual(next.active, .container("c"))
        next = SwitchboardDeckTabs.close(Set(row), pinned: row, active: .container("a"))
        XCTAssertEqual(next.pinned, [.engine]); XCTAssertEqual(next.active, .engine)
        next = SwitchboardDeckTabs.close([.container("x")], pinned: row, active: .network("default"))
        XCTAssertEqual(next.pinned, row); XCTAssertEqual(next.active, .network("default"))
    }

    func testSwitchboardDeckTabAndStatsRangeResolution() {
        // 1) No preference falls back to the resource's first supported tab (or .overview for empty lists).
        XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: nil, for: .container("web")), .logsExec)
        XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: nil, for: .clusterNode(cluster: "dev", node: "dev-cp")), .logsExec)
        XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: nil, for: .volume("pgdata")), .overview)
        XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: nil, for: .network("default")), .overview)
        XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: nil, supported: []), .overview)

        // 2) Stats stays open across containers and cluster nodes, falls back on volumes/networks/images, and restores on containers.
        let preferredStats: SwitchboardDeckTab = .stats
        XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: preferredStats, for: .container("web-a")), .stats)
        XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: preferredStats, for: .container("web-b")), .stats)
        XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: preferredStats, for: .clusterNode(cluster: "dev", node: "dev-w1")), .stats)
        XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: preferredStats, for: .volume("pgdata")), .overview)
        XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: preferredStats, for: .network("default")), .overview)
        XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: preferredStats, for: .image("postgres:17")), .overview)
        XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: preferredStats, for: .cluster("dev")), .logsExec)
        XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: preferredStats, for: .engine), .logsExec)
        XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: preferredStats, for: .container("web-c")), .stats)

        // 3) Files stays open across containers, falls back to Logs + Exec on cluster nodes (no Files tab), and restores on containers.
        XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: .files, for: .container("web-b")), .files)
        XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: .files, for: .clusterNode(cluster: "dev", node: "dev-w1")), .logsExec)
        XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: .files, for: .volume("pgdata")), .overview)
        XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: .files, for: .container("web-c")), .files)

        // 4) Inspect and Overview survive across every resource kind.
        for target: SwitchboardResourceID in [.container("a"), .volume("v"), .image("img:1"), .network("default"), .dns, .engine, .cluster("dev")] {
            XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: .inspect, for: target), .inspect)
            XCTAssertEqual(SwitchboardDeckTab.resolve(preferred: .overview, for: target), .overview)
        }

        // 5) Explicit supported request overrides preferred; unsupported request falls back to preferred then first supported.
        XCTAssertEqual(SwitchboardDeckTab.resolve(requested: .overview, preferred: .stats, for: .container("web")), .overview)
        XCTAssertEqual(SwitchboardDeckTab.resolve(requested: .files, preferred: .inspect, for: .volume("pgdata")), .inspect)
        XCTAssertEqual(SwitchboardDeckTab.resolve(requested: .files, preferred: .stats, for: .volume("pgdata")), .overview)

        // 6) Stats time range resolution preserves explicit history picks and applies stopped-container Live fallback.
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let thirtyMinAgo = now.addingTimeInterval(-1_800)
        let twoHoursAgo = now.addingTimeInterval(-7_200)

        // Default (no user choice): running -> Live, stopped with history -> recommended range, stopped without history -> 1H.
        XCTAssertEqual(StatsTimeRange.resolve(preferred: nil, running: true, latestRecordedDate: twoHoursAgo, now: now), .live)
        XCTAssertEqual(StatsTimeRange.resolve(preferred: nil, running: false, latestRecordedDate: thirtyMinAgo, now: now), .oneHour)
        XCTAssertEqual(StatsTimeRange.resolve(preferred: nil, running: false, latestRecordedDate: twoHoursAgo, now: now), .sixHours)
        XCTAssertEqual(StatsTimeRange.resolve(preferred: nil, running: false, latestRecordedDate: nil, now: now), .oneHour)

        // Explicit history pick (24H) survives switching to running or stopped containers (with or without history).
        XCTAssertEqual(StatsTimeRange.resolve(preferred: .twentyFourHours, running: true, latestRecordedDate: thirtyMinAgo, now: now), .twentyFourHours)
        XCTAssertEqual(StatsTimeRange.resolve(preferred: .twentyFourHours, running: false, latestRecordedDate: thirtyMinAgo, now: now), .twentyFourHours)
        XCTAssertEqual(StatsTimeRange.resolve(preferred: .twentyFourHours, running: false, latestRecordedDate: nil, now: now), .twentyFourHours)

        // Explicit Live pick falls back to recommended history on stopped containers with history, and restores Live on running containers.
        XCTAssertEqual(StatsTimeRange.resolve(preferred: .live, running: false, latestRecordedDate: twoHoursAgo, now: now), .sixHours)
        XCTAssertEqual(StatsTimeRange.resolve(preferred: .live, running: false, latestRecordedDate: nil, now: now), .live)
        XCTAssertEqual(StatsTimeRange.resolve(preferred: .live, running: true, latestRecordedDate: twoHoursAgo, now: now), .live)
    }

    func testValueMemoAndVisualContextResolution() {
        // 1) ValueMemo caches per equal key and recomputes on key change or invalidation.
        var memo = ValueMemo<[Int], Int>()
        var calls = 0
        let first = memo.get(for: [1, 2, 3]) { calls += 1; return 6 }
        let second = memo.get(for: [1, 2, 3]) { calls += 1; return 99 }
        XCTAssertEqual(first, 6)
        XCTAssertEqual(second, 6)
        XCTAssertEqual(calls, 1)

        let third = memo.get(for: [1, 2, 4]) { calls += 1; return 7 }
        XCTAssertEqual(third, 7)
        XCTAssertEqual(calls, 2)

        memo.invalidate()
        let fourth = memo.get(for: [1, 2, 4]) { calls += 1; return 70 }
        XCTAssertEqual(fourth, 70)
        XCTAssertEqual(calls, 3)

        // 2) Host resource classification.
        XCTAssertTrue(SwitchboardResourceID.engine.isHostResource)
        XCTAssertTrue(SwitchboardResourceID.builder.isHostResource)
        XCTAssertTrue(SwitchboardResourceID.dns.isHostResource)
        XCTAssertTrue(SwitchboardResourceID.registry("ghcr.io").isHostResource)
        XCTAssertFalse(SwitchboardResourceID.container("web").isHostResource)
        XCTAssertFalse(SwitchboardResourceID.network("default").isHostResource)
        XCTAssertFalse(SwitchboardResourceID.volume("pgdata").isHostResource)
        XCTAssertFalse(SwitchboardResourceID.image("nginx:latest").isHostResource)

        // 3) Selection without trace tints related storage and does not evaluate searchableFields lazily.
        var evaluatedFields = false
        let selectedCtx = SwitchboardVisualContext(
            focusedTarget: .container("web"),
            trace: nil,
            relatedStorage: [.volume("pgdata"), .image("nginx:latest")],
            commandQuery: "",
            hasParsedCommand: false
        )
        let webState = selectedCtx.rowState(for: .container("web"), searchableFields: { evaluatedFields = true; return ["web"] }())
        XCTAssertEqual(webState, SwitchboardRowVisualState(highlight: .selected, dimmed: false, relation: nil, isSelected: true))
        XCTAssertFalse(evaluatedFields)

        let volState = selectedCtx.rowState(for: .volume("pgdata"))
        XCTAssertEqual(volState, SwitchboardRowVisualState(highlight: .related, dimmed: false, relation: nil, isSelected: false))

        let otherState = selectedCtx.rowState(for: .container("redis"))
        XCTAssertEqual(otherState, SwitchboardRowVisualState(highlight: .normal, dimmed: false, relation: nil, isSelected: false))

        // 4) Active trace marks origin, related neighbors with relation tags, and dims unrelated rows and networks.
        let trace = SwitchboardTrace.Result(
            origin: .container("web"),
            originName: "web",
            relations: [
                .network("default"): "network",
                .volume("pgdata"): "mounts /data"
            ],
            links: []
        )
        let traceCtx = SwitchboardVisualContext(
            focusedTarget: .container("web"),
            trace: trace,
            relatedStorage: [.volume("pgdata")],
            commandQuery: "",
            hasParsedCommand: false
        )
        XCTAssertEqual(
            traceCtx.rowState(for: .container("web")),
            SwitchboardRowVisualState(highlight: .tracedOrigin, dimmed: false, relation: nil, isSelected: true)
        )
        XCTAssertEqual(
            traceCtx.rowState(for: .volume("pgdata")),
            SwitchboardRowVisualState(highlight: .traced, dimmed: false, relation: "mounts /data", isSelected: false)
        )
        let dimmedRow = traceCtx.rowState(for: .container("redis"))
        XCTAssertEqual(dimmedRow, SwitchboardRowVisualState(highlight: .normal, dimmed: true, relation: nil, isSelected: false))
        XCTAssertEqual(dimmedRow.opacity, 0.40)

        let defaultNetState = traceCtx.networkState(name: "default", memberContainerIDs: ["web", "redis"])
        XCTAssertEqual(defaultNetState, SwitchboardNetworkVisualState(isTraced: true, isSelected: false, dimmed: false))
        let childOnlyNetState = traceCtx.networkState(name: "backend", memberContainerIDs: ["web"])
        XCTAssertEqual(childOnlyNetState, SwitchboardNetworkVisualState(isTraced: false, isSelected: false, dimmed: false))
        let unrelatedNetState = traceCtx.networkState(name: "isolated", memberContainerIDs: ["redis"])
        XCTAssertEqual(unrelatedNetState, SwitchboardNetworkVisualState(isTraced: false, isSelected: false, dimmed: true))
        XCTAssertEqual(unrelatedNetState.opacity, 0.44)

        // 5) Free-text filter highlights hits and dims misses; parsed commands disable text filtering.
        let filterCtx = SwitchboardVisualContext(
            focusedTarget: .container("web"),
            trace: nil,
            relatedStorage: [.volume("pgdata")],
            commandQuery: "red",
            hasParsedCommand: false
        )
        XCTAssertEqual(
            filterCtx.rowState(for: .container("redis"), searchableFields: ["redis", "redis:7"]),
            SwitchboardRowVisualState(highlight: .traced, dimmed: false, relation: nil, isSelected: false)
        )
        XCTAssertEqual(
            filterCtx.rowState(for: .container("web"), searchableFields: ["web", "nginx"]),
            SwitchboardRowVisualState(highlight: .selected, dimmed: true, relation: nil, isSelected: true)
        )
        XCTAssertEqual(
            filterCtx.rowState(for: .volume("pgdata"), searchableFields: ["pgdata"]),
            SwitchboardRowVisualState(highlight: .normal, dimmed: true, relation: nil, isSelected: false)
        )

        let parsedCmdCtx = SwitchboardVisualContext(
            focusedTarget: nil,
            trace: nil,
            relatedStorage: [],
            commandQuery: "logs web",
            hasParsedCommand: true
        )
        XCTAssertFalse(parsedCmdCtx.filterByQuery)
        XCTAssertEqual(
            parsedCmdCtx.rowState(for: .container("redis"), searchableFields: ["redis"]),
            SwitchboardRowVisualState(highlight: .normal, dimmed: false, relation: nil, isSelected: false)
        )

        // 6) label: filter matches only containers with matching labels, even when parsedCommand is present.
        let labelCtx = SwitchboardVisualContext(
            focusedTarget: nil,
            trace: nil,
            relatedStorage: [],
            commandQuery: "label:env=prod",
            hasParsedCommand: true
        )
        XCTAssertTrue(labelCtx.filterByQuery)
        XCTAssertEqual(
            labelCtx.rowState(for: .container("web"), searchableFields: ["web"], labels: ["env": "prod"]),
            SwitchboardRowVisualState(highlight: .traced, dimmed: false, relation: nil, isSelected: false)
        )
        XCTAssertEqual(
            labelCtx.rowState(for: .container("dev"), searchableFields: ["dev"], labels: ["env": "dev"]),
            SwitchboardRowVisualState(highlight: .normal, dimmed: true, relation: nil, isSelected: false)
        )
        XCTAssertEqual(
            labelCtx.rowState(for: .volume("pgdata"), searchableFields: ["pgdata", "env=prod"]),
            SwitchboardRowVisualState(highlight: .normal, dimmed: true, relation: nil, isSelected: false)
        )
    }

    func testPreparedStatsSeriesFilteringScalesAndEvents() {
        let start = Date(timeIntervalSince1970: 1_750_000_000)
        let end = start.addingTimeInterval(3_600)
        let p0 = StatsChartPoint(
            timestamp: start.addingTimeInterval(60),
            segmentID: 0,
            cpuPercent: nil,
            memoryUsageBytes: 128 * 1_048_576,
            networkRxRate: nil,
            networkTxRate: 4_096,
            numProcesses: 12
        )
        let p1 = StatsChartPoint(
            timestamp: start.addingTimeInterval(120),
            segmentID: 0,
            cpuPercent: 140,
            memoryUsageBytes: 256 * 1_048_576,
            networkRxRate: 100_000,
            networkTxRate: 20_000,
            numProcesses: 16
        )
        let p2 = StatsChartPoint(
            timestamp: start.addingTimeInterval(1_800),
            segmentID: 1,
            cpuPercent: 25,
            memoryUsageBytes: 64 * 1_048_576,
            networkRxRate: 2_000,
            networkTxRate: nil,
            numProcesses: nil
        )
        let series = StatsSeries(
            points: [p0, p1, p2],
            range: .oneHour,
            startDate: start,
            endDate: end,
            cpuAvg: 82.5,
            cpuPeak: 140,
            memoryAvgBytes: 149 * 1_048_576,
            memoryPeakBytes: 256 * 1_048_576,
            memoryLimitBytes: 512 * 1_048_576,
            networkRxAvg: 51_000,
            networkRxPeak: 100_000,
            networkTxAvg: 12_000,
            networkTxPeak: 20_000,
            pidsAvg: 14,
            pidsPeak: 16,
            hasGaps: true,
            singlePointSegments: [1]
        )

        let events: [ResourceEvent] = [
            ResourceEvent(containerID: "web", timestamp: start.addingTimeInterval(-30), kind: .started),
            ResourceEvent(containerID: "web", timestamp: start.addingTimeInterval(300), kind: .restarted),
            ResourceEvent(containerID: "web", timestamp: start.addingTimeInterval(600), kind: .cpuSpike, durationSeconds: 45, peakValue: 9_500),
            ResourceEvent(containerID: "web", timestamp: start.addingTimeInterval(3_590), kind: .memoryAtLimit, durationSeconds: 120, peakValue: 500_000_000)
        ]

        let prepared = PreparedStatsSeries.build(series: series, events: events, cpuCores: 2, memoryLimitBytes: 512 * 1_048_576)

        XCTAssertEqual(prepared.cpuPoints.count, 2)
        XCTAssertEqual(prepared.singleCPUPoints.count, 1)
        XCTAssertEqual(prepared.singleCPUPoints[0].timestamp, p2.timestamp)
        XCTAssertEqual(prepared.memoryPoints.count, 3)
        XCTAssertEqual(prepared.singleMemoryPoints.count, 1)
        XCTAssertEqual(prepared.networkRxPoints.count, 2)
        XCTAssertEqual(prepared.singleNetworkRxPoints.count, 1)
        XCTAssertEqual(prepared.networkTxPoints.count, 2)
        XCTAssertEqual(prepared.singleNetworkTxPoints.count, 0)
        XCTAssertTrue(prepared.hasNetworkRatePoints)
        XCTAssertEqual(prepared.pidPoints.count, 2)
        XCTAssertEqual(prepared.singlePIDPoints.count, 0)

        XCTAssertEqual(prepared.cpuYMax, 200)
        XCTAssertEqual(prepared.cpuYTicks, [0, 100, 200])
        XCTAssertLessThan(abs(prepared.networkYMax - 115_000), 0.01)
        XCTAssertEqual(prepared.pidsYMax, 20)
        XCTAssertEqual(prepared.visibleLifecycleEvents.count, 1)
        XCTAssertEqual(prepared.visibleLifecycleEvents[0].kind, ResourceEventKind.restarted)
        XCTAssertEqual(prepared.cpuSpikeBands.count, 1)
        XCTAssertEqual(prepared.memoryLimitBands.count, 1)
        XCTAssertEqual(prepared.memoryLimitBands[0].end, end)
        XCTAssertEqual(prepared.sortedEventsDescending.first?.kind, ResourceEventKind.memoryAtLimit)
        XCTAssertEqual(prepared.sortedEventsDescending.last?.kind, ResourceEventKind.started)
        XCTAssertEqual(prepared.xTicks(compact: true), StatsHistory.xAxisTicks(from: start, to: end, range: .oneHour, compact: true))
        XCTAssertEqual(prepared.xTicks(compact: false), StatsHistory.xAxisTicks(from: start, to: end, range: .oneHour, compact: false))
    }
}

final class Chunks: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func append(_ chunk: String) { lock.lock(); items.append(chunk); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
}

// A dependency-free test runner also works with Command Line Tools (no Xcode/XCTest required).
func XCTFail(_ message: String) { fatalError(message) }
func XCTAssertTrue(_ value: Bool) { precondition(value) }
func XCTAssertFalse(_ value: Bool) { precondition(!value) }
func XCTAssertNil<T>(_ value: T?) { precondition(value == nil) }
func XCTAssertNotNil<T>(_ value: T?) { precondition(value != nil) }
func XCTUnwrap<T>(_ value: T?) throws -> T { guard let value else { throw ArcaError.message("Unexpected nil") }; return value }
func XCTAssertEqual<T: Equatable>(_ a: T, _ b: T) { precondition(a == b, "Values differ: \(a) != \(b)") }
func XCTAssertGreaterThan<T: Comparable>(_ a: T, _ b: T) { precondition(a > b) }
func XCTAssertLessThan<T: Comparable>(_ a: T, _ b: T) { precondition(a < b) }
func XCTAssertThrowsError<T>(_ expression: @autoclosure () throws -> T) {
    do { _ = try expression(); fatalError("Expected an error") } catch { }
}
func XCTAssertNoThrow<T>(_ expression: @autoclosure () throws -> T) {
    do { _ = try expression() } catch { fatalError("Unexpected error: \(error)") }
}
@main struct ArcaChecks {
    static func main() async throws {
        let suite = ArcaCoreTests()
        try suite.testNativeManagedContainerAndPorts()
        try suite.testNativeImagesPreserveRegistryPort()
        suite.testImageReferencesKeepPortsAndDigests()
        suite.testNativeBackendUsesConfiguredCLI()
        try suite.testTokenizerDoesNotEvaluateShell()
        suite.testNativeCatalogIncludesAllFeatureGroups()
        suite.testNativeHelpRejectsFallbackRootHelp()
        try suite.testRunArgumentsKeepEnvironmentLiteral()
        try suite.testNativeDetailsAndStats()
        try suite.testRunFormFlags()
        try suite.testBuildNetworkAndVolumeForms()
        try suite.testApple180Features()
        try suite.testContainerFiles()
        suite.testTextTablesAndResourceHelpers()
        try suite.testContainerFeatures()
        try suite.testKubernetesClusters()
        try suite.testClusterListJSON()
        try suite.testContainerDNSDefaults()
        try suite.testReleaseVersions()
        try await suite.testShellQuoteRoundTrip()
        suite.testInstallerPackageComesFromOfficialReleases()
        suite.testArcaUpdatesComeFromOwnSignedReleases()
        try suite.testUpdateChecks()
        try await suite.testTerminalScriptQuotesEveryPart()
        try await suite.testLargeStdoutAndStderrDoNotDeadlock()
        try await suite.testOutputStreamsWhileRunning()
        try await suite.testOversizedOutputStopsEarly()
        try await suite.testOutputLimitCanBeRaised()
        try await suite.testNonzeroExitIsReported()
        try await suite.testTimeoutTerminatesProcess()
        try await suite.testCancellationTerminatesProcess()
        suite.testTopologyAgentContextJSON()
        try suite.testSwitchboardParsers()
        try suite.testSwitchboardTraceAndFaults()
        suite.testSwitchboardContainerFaultRule()
        try suite.testSwitchboardCommandParserAndNodeGuard()
        try suite.testSwitchboardDestructiveAndInteractiveCLI()
        try suite.testSwitchboardRunPortsAndEmptyKubeconfig()
        try suite.testSwitchboardReviewEdgeCases()
        try suite.testSwitchboardOfflineResetPollTiersAndDropdownSelection()
        try suite.testSwitchboardFollowUpHelpers()
        try suite.testSwitchboardCrispHelpers()
        suite.testSwitchboardColumnLayout()
        try suite.testDockerBuildCommandLines()
        try suite.testDockerCommandRoutes()
        try suite.testDockerTranslationsAndListings()
        try suite.testArcaCLIRoutesAndRunFlags()
        try suite.testPrunePlanAndContainerResourceDefaults()
        try suite.testImageSlimPlan()
        try suite.testComposeFileLoading()
        try suite.testComposePlans()
        try suite.testComposeImageChangesUnsetVariablesStatsRecordingTicksAndWeights()
        try suite.testComposeCommandLine()
        try suite.testComposeStacksLayoutPlanHealthAndLogs()
        try suite.testStatsQueryUsageAndMemoryAuto()
        suite.testInspectSearchAndJSONPath()
        try suite.testStatsHistoryCoreLogic()
        try await suite.testStatsSourceAbstraction()
        try await suite.testXPCStatsDecodingDeltaMathAndFallback()
        try await suite.testStatsDatabasePersistence()
        try await suite.testStatsDatabaseSevenDaySizeProbe()
        try await suite.testStatsHistoryReaderAndRuns()
        try await suite.testStatsDatabaseV4ToV5Migration()
        try suite.testVolumeUsageImageCatalogAndNetworkDetails()
        try suite.testDiskOverviewAndScanner()
        try suite.testResourceEventDetectorEpisodesAndLifecycle()
        try suite.testResourceAlertEngineRulesCooldownAndArcaStop()
        try suite.testNetworkTrafficAggregationGapsAndMultiNetwork()
        try suite.testXPCExitWaitReplyDecoding()
        try suite.testBootLogTellsRequestedStopsFromFailures()
        try await suite.testStatsDatabaseEventsMigrationRetentionAndClear()
        suite.testSwitchboardDeckTabAndStatsRangeResolution()
        suite.testValueMemoAndVisualContextResolution()
        suite.testPreparedStatsSeriesFilteringScalesAndEvents()
        suite.testDeckTabsCloseWhenResourcesAreGone()
        try suite.testLegacyHarborMigration()
        suite.testTerminalTextAndLogChanges()
        suite.testMenuBarListGroupsAndFolds()
        try await suite.testRunnerResultLimitAndPolling()
        print("PASS: 79 checks — update checks (source build comparison, checkout state, Homebrew lag, builder image), menu bar list grouping, native JSON, registry ports, image references, native CLI path, tokenizer, command catalog, scoped help, literal arguments, details and stats, run form flags, build/network/volume forms, Apple Container 1.8.0 features (label filters, volume journal, vmnet subnets, builder debug), container files, text tables, aliases, partial image lists and commit, Kubernetes clusters, cluster list JSON, container DNS defaults, release versions, shell quoting, installer source, Arca update versions / releases / routes, Terminal script, large output, streaming output, output limit, raised output limit, errors, timeout, cancellation, topology agent context JSON, switchboard resource parsers, switchboard trace and faults, switchboard container fault rule, switchboard command parser and node lifecycle guard, switchboard destructive and interactive CLI guards, switchboard run ports and empty kubeconfig, switchboard review edge cases, switchboard offline reset / poll tiers / dropdown selection, switchboard follow-up helpers (VM meta, deck tabs, trace labels, exec status, run/build drafts, command tokens, trace bar layout), switchboard crisp helpers (exec exit labels, container cause text, selected container storage relation set), switchboard column layout and toggle rules, docker build command lines (paths, secrets, outputs, notes, recent builds, Build panel), Terminal docker routes and install target, docker command translations (run, rm, logs, restart, inspect, prunes, volumes, networks, login, refusals) and docker ps / images / port listings and --format templates, arca CLI routes / run flags / sysctl / pull platform / prune options / defaults, prune plan and [container] resource defaults, image slim plan (variants, tags slimmed together, platforms containers use, save/load/prune), compose files (YAML, interpolation, .env, refusals), compose image changes / unset variables, arca stats --record, stats ticks and covered-time weights, compose up/down plans (web + db, three-segment topology, recreate by hash, orphans) and command lines, compose stacks (labels + files, remembered down stacks, topology layout, Up plan per service, health probes, merged logs, stack trace and deck tabs), arca stats history reads / summaries / usage advice / --memory auto, stats history reader and container runs, stats DB v4->v5 migration with a reader open, inspect search and JSON paths, volume real usage / active image running state / network details & IPv4 pool math, stats history core logic (1 s cadence, retention, rates, 1m rollups, downsampling, gap segmentation, hover snapping, storage summary), StatsSource abstraction, XPC stats decoding / delta math / CLI fallback, SQLite WAL compact integer persistence, 7-day 1 s storage size probe, resource event detector (episodes, hysteresis, startedDate/counter-reset restarts, exits), resource alert engine (sustained CPU/memory, hysteresis, cooldown, restart-loop window, Arca-issued stop and start suppression), per-network traffic aggregation (gaps, multi-network members, header rate chip), XPC exit-wait reply decoding, requested stops vs failures from the boot log, SQLite v3->v4 stats_events migration / retention / clear, disk overview breakdown / corrected reclaimable / bundle scanner / selection argv, switchboard deck sub-tab and stats range resolution, deck tabs closing when their resource is gone, value memo and switchboard visual context resolution, prepared stats series filtering / scales / events, one-time dev.local.arca and Harbor settings / stats folder / docker link migration, terminal text cleaning / log tail and append detection / line filter, command result limit and polling")
    }
}
