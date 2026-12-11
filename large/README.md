# jambonz Large CloudFormation Deployment

This directory contains the base CloudFormation template for "jambonz large" - a highly scalable multi-tier architecture with separate SBC SIP, SBC RTP, Feature Server, Web Server, and Monitoring components, backed by Aurora Serverless MySQL and ElastiCache Redis. Suitable for large-scale production workloads requiring maximum scalability and separation of concerns.

**Important:** Do not deploy `_jambonz-base-template.yaml` directly. Instead, run `../generate-cf.sh` from the project root to generate a deployable template.

Use this Cloudformation deployment for production workloads requiring high availability and scalability that need to scale to over 1,500 concurrent calls.

## Architecture

The large deployment creates:

- **SBC SIP Auto Scaling Group** - Handles SIP signaling with drachtio
- **SBC RTP Auto Scaling Group** - Handles RTP media with rtpengine
- **Feature Server Auto Scaling Group** - Runs jambonz application logic with FreeSWITCH
- **Web Server** - Hosts the portal, API, and public apps. Either a single instance with an Elastic IP, or an Auto Scaling group (1-4 instances) behind an internet-facing ALB - see [Web server deployment](#web-server-deployment)
- **Monitoring Server** - Hosts Grafana, Homer, Jaeger, InfluxDB, and Cassandra
- **Aurora Serverless v2** - MySQL database cluster: a writer and a reader (two instances, so
  twice the cost of one) - see [Database high availability](#database-high-availability)
- **ElastiCache** - Redis for caching and pub/sub: a primary and a replica in two availability zones,
  with automatic failover (two nodes, so twice the cost of one)
- **Recording Cluster** - Auto-scaling recording servers behind an internal ALB (always deployed)

## Prerequisites

- AWS CLI and credentials configured
- `yq` installed (YAML processor)
- An existing EC2 Key Pair in the target region
- An AWS account with permissions to create VPCs, EC2 instances, IAM roles, RDS, ElastiCache, and Elastic IPs

## Parameters

| Parameter | Description | Default |
|-----------|-------------|---------|
| `Architecture` | CPU architecture: `amd64` (x86_64) or `arm64` (Graviton). Allowed values are limited to the architectures whose AMIs were copied | amd64 |
| `KeyName` | EC2 Key Pair name for SSH access. Required unless `EnableSessionManager` is true, when it may be blank (no key pair on any server) | (required) |
| `URLPortal` | DNS name for the portal | (required) |
| `WebServerDeployment` | `single-instance` or `autoscaling-alb` - see [Web server deployment](#web-server-deployment) | single-instance |
| `HostedZoneId` | `autoscaling-alb`: Route 53 zone containing `URLPortal`; the stack issues the ALB certificate and creates the web DNS records | (none) |
| `WebCertificateArn` | `autoscaling-alb`: your own ACM certificate for the ALB, instead of `HostedZoneId` | (none) |
| `EnablePcaps` | Enable PCAPs for SIP traffic | (required) |
| `InstanceTypeSbcSip` | EC2 instance type for SBC SIP servers | c5n.xlarge |
| `InstanceTypeSbcRtp` | EC2 instance type for SBC RTP servers | c5n.xlarge |
| `InstanceTypeFeatureServer` | EC2 instance type for Feature servers | c5n.xlarge |
| `FeatureServerMaxSize` | Maximum size of the Feature Server Auto Scaling group; raise `DatabaseMaxConnections` with it | 8 |
| `InstanceTypeWebserver` | EC2 instance type for Web server | c5n.xlarge |
| `InstanceTypeMonitoringServer` | EC2 instance type for Monitoring server | c5n.xlarge |
| `RecordingInstanceType` | EC2 instance type for Recording servers | t2.xlarge |
| `ElastiCacheNodeType` | ElastiCache node type, for each of the two Redis nodes | cache.t3.medium |
| `AuroraDBMinCapacity` | Aurora Serverless min ACU | 0.5 |
| `AuroraDBMaxCapacity` | Aurora Serverless max ACU | 8 |
| `DatabaseMaxConnections` | `max_connections` on the Aurora instance; see [Database connections](#database-connections) | 1200 |
| `ApiCallCreateRateLimit` | Calls one account or API key may create through the REST API per minute; over the limit the API answers 429 | 4000 |
| `AllowedSshCidr` | **Required** unless `EnableSessionManager` is true, when it may be blank (no SSH rule is created). CIDR allowed to SSH to the instances: your admin IP as `x.x.x.x/32`, or your VPN range | (none) |
| `EnableSessionManager` | Reach the servers through AWS Systems Manager Session Manager. See [Session Manager access](#session-manager-access) | false |
| `PrivateSubnets` | Put every tier that does not face the internet in private subnets. See [Private subnets](#private-subnets) | false |
| `PrivateSubnet1CIDR`, `PrivateSubnet2CIDR` | CIDRs of the private subnets, when the stack creates the VPC | 172.20.20.0/24, 172.20.21.0/24 |
| `ExistingPrivateSubnetIds` | Two private subnet ids, when `PrivateSubnets` is true and `ExistingVpcId` is set | (blank) |
| `AllowedHttpCidr` | CIDR for HTTP/HTTPS access | 0.0.0.0/0 |
| `AllowedSipCidr` | CIDR for SIP access | 0.0.0.0/0 |
| `AllowedSmppCidr` | CIDR for SMPP access | 0.0.0.0/0 |
| `AllowedRtpCidr` | CIDR for RTP traffic | 0.0.0.0/0 |
| `VpcCidr` | CIDR range of the VPC. When using an existing VPC, set this to that VPC's CIDR | 172.20.0.0/16 |
| `ExistingVpcId` | Optional. Blank creates a new VPC; set to a `vpc-...` id to deploy into a VPC you already have | (blank) |
| `ExistingSubnetIds` | Optional. Required when `ExistingVpcId` is set: exactly two public subnet ids in different AZs, comma separated with no spaces | (blank) |
| `MySQLUsername` | Database master (admin) username. Used only by the web servers at boot, to create and migrate the schema; the applications log in as `jambonz_app` (see [Database logins](#database-logins)) | admin |
| `Cloudwatch` | Enable CloudWatch logging | true |
| `CloudwatchLogRetention` | Days to retain CloudWatch logs (1–365). Enforced on the log groups: a shorter value deletes older events. SOC 2 typically expects ≥ 90 | 90 |
| `EnableEBSEncryption` | Encrypt all EBS volumes | no |
| `PermissionsBoundaryArn` | Optional. ARN of an IAM managed policy set as the permissions boundary on every role the stack creates, for AWS Organizations that require one | (blank) |
| `KrispApiKey` | Optional Krisp API key for noise isolation and turn-taking (contact support@jambonz.org for info) | (none) |
| `AicApiKey` | Optional ai-coustics SDK license key for the aicoustics noise isolation and VAD vendors (obtain from ai-coustics) | (none) |
| `EnableOpenTelemetry` | Enable OpenTelemetry tracing (Cassandra, Jaeger). Increases resource usage | false |
| `DbCachingTTS` | Seconds to cache DB query results (0=no caching) | 0 |
| `StatsSampleRate` | Sampling rate for metrics (0-1) | 1 |
| `WebMonitoringDiskSize` | Disk size in GB for Monitoring server | 200 |

> **Instance type / architecture:** the `Architecture` parameter (dropdown, default `amd64`)
> selects both the AMIs and the instance-type defaults for every role. Its allowed values are
> the architectures whose AMIs `generate-cf.sh` copied — pick "both" there to make it
> selectable at deploy time. The `InstanceType*` defaults shown above (`c5n.xlarge`) are the
> amd64 defaults; leave them blank to use the architecture- and region-optimized default.
> arm64 (Graviton) uses `c7g.xlarge` (or `t4g`/`c6g` where `c7g` is unavailable), with
> recording servers on the burstable `t4g` tier. If you set an instance type explicitly, match
> it to the selected architecture. arm64 availability is region-dependent — see the top-level
> README.

## Web server deployment

`WebServerDeployment` chooses how the web tier (portal, API, public apps) is deployed:

- **`single-instance`** (default) - one EC2 instance with an Elastic IP. nginx on the
  instance serves HTTP; add TLS after deploy with certbot (see
  [Enable HTTPS](#enable-https-for-the-portal)).
- **`autoscaling-alb`** - an Auto Scaling group of web servers (min 1, max 4, starting at 1,
  scaling on 60% average CPU) behind an internet-facing Application Load Balancer. The ALB
  terminates TLS with an ACM certificate and redirects HTTP to HTTPS, so there is no certbot
  step and the portal is configured for `https://` from the start. Instances are replaced one
  at a time on stack updates.

For `autoscaling-alb`, the load balancer needs a certificate. There are two ways to provide one:

- **Let the stack do it (recommended): set `HostedZoneId`** to the Route 53 public hosted zone
  that contains `URLPortal`. The stack requests an ACM certificate for `URLPortal` and its
  `api.`, `grafana.` and `public-apps.` subdomains, validates it through DNS in that zone, and
  creates those four records pointing at the load balancer. ACM renews the certificate
  automatically. Stack creation waits for the certificate to be issued, usually a few minutes.
  ACM's validation records (CNAMEs beginning with `_`) may stay in the zone after the stack is
  deleted.
- **Bring your own: set `WebCertificateArn`** to a certificate you requested or imported in ACM
  **in the same region**. It must cover `URLPortal` and its `api.`, `grafana.` and
  `public-apps.` subdomains, e.g. `my-domain.example.com` plus `*.my-domain.example.com`. Then
  point those names at the `WebLoadBalancerDnsName` output yourself.

If you set both, the stack uses your certificate and still creates the DNS records.
`HostedZoneId` is rejected with `single-instance`.

The initial admin password is the same in both modes: the stack's unique ID, shown in the
`WebPortalPassword` output.

## Secrets

The stack generates every secret it needs: the two database passwords, the JWT and
encryption secrets, and the credential the feature servers present to the recording servers.
It keeps them in Secrets Manager and copies them into SSM Parameter Store as SecureString
parameters:

| Path | Read by |
|---|---|
| `/jambonz/<stack-name>/common` | SIP, feature, web and recording servers |
| `/jambonz/<stack-name>/web` | web servers (the database master password) |
| `/jambonz/<stack-name>/fs` | feature servers |
| `/jambonz/<stack-name>/recording` | recording servers |

No secret is written to an instance's disk or to its user data. The jambonz apps, drachtio and
the recording uploader fetch their values from Parameter Store each time they start. Each tier's instance role can read only the paths for its tier.
The parameters are deleted with the stack.

To change a value, update the parameter, then restart the processes that read it. **Never
change `ENCRYPTION_SECRET` once the system holds data.** It encrypts the vendor credentials
stored in the database, and changing it makes them unreadable.

### Database logins

The database has two logins, each with a generated password:

| Login | Used by | Can do |
|---|---|---|
| `jambonz_app` | every jambonz application, on every tier | read and write rows in the `jambones` schema. It cannot change the schema, see any other schema, or manage users. |
| the master user (`MySQLUsername`, default `admin`) | the web servers, at boot only | create and migrate the schema, and create `jambonz_app` |

The `jambonz_app` password is `common/JAMBONES_MYSQL_PASSWORD`. The master password is
`web/MYSQL_ADMIN_PASSWORD`, which only the web servers' role can read; no application is
started with it. The RTP and monitoring servers can read neither.

Each web server creates or updates `jambonz_app` when it boots, after it has seeded or
migrated the schema, so on a new stack the other tiers log connection errors until the first
web server has finished booting. To rotate the application password, update both
`common/JAMBONES_MYSQL_PASSWORD` and `common/JAMBONES_MYSQL_WRITE_PASSWORD` (and
`recording/MYSQL_PASSWORD`), replace a web server so that it applies the new password to the
database, then restart the applications.

**Updating a stack created from an earlier release.** Earlier releases ran every application
as the master user. After the update, `common/JAMBONES_MYSQL_PASSWORD` holds the
`jambonz_app` password, while servers launched before the update are still configured with
the master username. They keep working on the connections and settings they already hold,
but a process that restarts on one of them will fail to log in. Replace the web servers
first (they create the login), then the other tiers, in one maintenance window.

## Deploying into an existing VPC

By default the stack creates its own VPC, two public subnets, internet gateway and route
tables, and nothing else is required. To deploy into a VPC you already have, set these
parameters:

| Parameter | Example |
|-----------|---------|
| `ExistingVpcId` | `vpc-0abc123def456789` |
| `ExistingSubnetIds` | `subnet-0aaaaaaaaaaaaaaaa,subnet-0bbbbbbbbbbbbbbbb` — exactly two, comma separated, **no spaces** |
| `VpcCidr` | `172.20.0.0/16` — the CIDR of that VPC, **not** a new range |

Leave `ExistingVpcId` blank and the stack behaves exactly as it always has. When it is set,
`PublicSubnet1CIDR` and `PublicSubnet2CIDR` are ignored.

The *shape* of both new parameters is validated before any resource is created, so the wrong
number of subnets, a stray space, a malformed id, or setting one parameter without the other
is rejected in seconds instead of failing 20 minutes into a create and rolling back.

What is **not** checked, and you must verify yourself: that the subnets actually exist, that
they are two *different* subnets in two *different* AZs, that they belong to
`ExistingVpcId`, and that `VpcCidr` matches the real VPC. The `VpcCidr` pattern only checks
the shape - it accepts `999.999.999.999/99`.

> **Passing two subnets on the CLI.** The `--parameters ParameterKey=...,ParameterValue=...`
> shorthand splits on *every* comma, so the AWS CLI reads the second subnet as a new key and
> the command fails to parse before it ever reaches CloudFormation. The comma needs escaping
> **and** the argument needs shell quoting, or the shell eats the backslash and you get the
> same failure:
>
> ```bash
> # correct - single quotes keep the backslash intact
> --parameters 'ParameterKey=ExistingSubnetIds,ParameterValue=subnet-0aaa\,subnet-0bbb'
> ```
>
> A JSON parameter file avoids the problem entirely and is what the Terraform harness in
> `cloudformation_terraform` emits: `--parameters file://params.json`.

### `ExistingVpcId` cannot be changed after the stack is created

Treat it as a create-time-only decision. Switching a live stack from its own VPC to an
existing one (or back) cannot succeed: the security groups, DB subnet group and cache
subnet group all carry fixed physical names, so the required replacement collides with
itself, and the old VPC cannot be deleted while its ENIs remain. The stack ends in
`UPDATE_ROLLBACK_FAILED`.

The dangerous direction is accidental. **CloudFormation substitutes the template default
for any parameter you omit on an update — it does not keep the previous value.** So an
update that forgets `ExistingVpcId` silently flips back to "create a new VPC". Always pass
it explicitly, or use `--parameters ParameterKey=ExistingVpcId,UsePreviousValue=true`, on
every update. `aws cloudformation deploy` and console updates that start from the existing
parameter set are not affected.

### Requirements for the VPC and subnets you supply

- **Two subnets, in two different availability zones.** The Aurora database, the ElastiCache
  cluster and the recording load balancer all require two AZs. The parameter pattern
  enforces that you pass exactly two ids, but it cannot tell whether they are in different
  AZs or whether you pasted the same id twice — either produces
  `DBSubnetGroupDoesNotCoverEnoughAZs` or "At least two subnets in two different
  Availability Zones must be specified" part-way into the create.
- **These two subnets must be public** — each needs a default route (`0.0.0.0/0`) to an
  internet gateway. jambonz needs public IPs for SIP, RTP and the portal, and instances
  download packages from the internet on first boot. To run the other tiers in private
  subnets, pass those separately in `ExistingPrivateSubnetIds` (see "Private subnets").
- **Auto-assign public IPv4 must be enabled on both subnets, and this failure is silent.**
  The SBC and feature server instances request a public IP explicitly, but the web server, the monitoring server and the recording servers
  inherit it from the subnet setting — and AWS defaults auto-assign to **off** for subnets
  you create yourself. Without it those instances come up with no public
  address, their first-boot UserData cannot reach Parameter Store and never completes, and
  the recording instances never pass their load balancer health check. Nothing in these
  templates signals boot success, so **CloudFormation still reports `CREATE_COMPLETE`** —
  you get a green stack and a broken cluster. Verify the setting before deploying: in the
  console, *Subnet → Actions → Edit subnet settings → Enable auto-assign public IPv4
  address*.
- **The subnets need room to scale.** An internet-facing Application Load Balancer requires
  each of its subnets to be at least a `/27` and to have 8 free addresses, and the
  auto-scaling groups here can reach 24 instances between them, plus the standalone
  instances and the RDS/ElastiCache ENIs. Subnets smaller than `/27` fail load balancer
  creation outright; `/24`s that already hold your own workloads instead stall scale-out with
  `InsufficientFreeAddressesInSubnet` during a call surge, which raises no stack event. The
  created-VPC path never hit this because it always carves fresh `/24`s.
- **Check the subnets' Network ACLs.** A fresh VPC gets an allow-all NACL, so this never
  mattered before. A locked-down enterprise subnet that only permits 80/443 will
  statelessly drop SIP (5060/5061/8443) and RTP (UDP 40000-60000) while every security group
  still looks correct — calls connect with no audio and there is nothing in the stack events
  to point at.
- **`VpcCidr` must match the existing VPC's CIDR.** CloudFormation cannot look up the CIDR
  of an existing VPC, so you have to tell it, and nothing verifies your answer. It is passed
  to the SIP and feature servers as `JAMBONES_NETWORK_CIDR`, which is how jambonz tells
  internal traffic from external. Get it wrong — for instance by leaving the default while
  your VPC is `10.42.0.0/16` — and SIP between the tiers is misclassified. Nothing fails at
  deploy time; the stack reaches `CREATE_COMPLETE` and calls die with no obvious cause. It
  no longer drives any security group rule (see below).
- **DNS resolution and DNS hostnames should be enabled** on the VPC. The stack enables both
  on the VPC it creates, and the database and cache endpoints are resolved by name. Note
  that `enableDnsHostnames` is **off** by default for a VPC you created yourself, so check
  rather than assume.
- The subnets must be in the region the template was generated for.

### Security: which tier can reach which

No rule between jambonz components is written against the VPC's address range. Each one
names the security group of the tier that makes the connection, and the port. Another
workload in the same VPC, or a jambonz tier that has no business with a service, has no
path to it.

| Service | Port(s) | Reachable from |
|---------|---------|----------------|
| Aurora MySQL | 3306 | SIP, feature, web and recording servers |
| ElastiCache Redis | 6379 | SIP, RTP, feature and web servers |
| InfluxDB (monitoring server) | 8086 | SIP, RTP, feature, web and recording servers |
| SIP capture, HEP (monitoring server) | 9060/udp | SIP and RTP servers |
| SIP capture retrieval, Grafana, jaeger-query (monitoring server) | 9080, 3010, 16686 | web servers |
| jaeger-collector OTLP (monitoring server) | 4318 | feature servers |
| Feature server HTTP | 3000-3009 | web servers, and the other feature servers (conference and queue handoffs) |
| Feature server SIP | 5060 tcp and udp | SIP servers |
| Feature server RTP | 16000-32000/udp | RTP servers |
| SIP server SIP, from inside | 5060 tcp and udp | feature servers and the other SIP servers; udp only from the RTP servers |
| SIP server DTMF events | 22224-22233/udp | RTP servers |
| RTP server rtpengine control | 22222/udp, 8080 | SIP servers |
| RTP server SIP OPTIONS | 5060/udp | SIP servers |
| RTP server media, from inside | 40000-60000/udp | feature servers and the other RTP servers |

The RTP servers cannot reach the database. InfluxDB and the SIP capture store have no login
in this release, so these rules are what limits access to them.

Rules that earlier releases opened to the whole VPC and that no jambonz component uses are
gone: 3000-3009, 9090, 22223/udp and 8080 on the SIP servers, and 8088 and 14268-14269 on
the monitoring server. If you run something of your own in the VPC that connects to one of
these services (a database client on a bastion, a Prometheus server that scrapes drachtio on
9090), add a rule for it to the relevant security group after the stack is created or
updated.

### What the stack does and does not touch

It still creates its own security groups, Elastic IPs, database subnet group, cache subnet
group and load balancer, inside your VPC. It does not add, remove or modify any subnet,
route table, route or gateway in your VPC.

One exception on teardown: every Elastic IP carries `DeletionPolicy: Retain`, so
`delete-stack` reaches `DELETE_COMPLETE` and leaves 3 Elastic IPs allocated and billed. Release them
by hand after deleting the stack, or they sit in your account unattached.

## Generate and Deploy

First, generate the CloudFormation template:

```bash
cd ..  # Go to project root
./generate-cf.sh
# Follow prompts to select 'large', the CPU architecture (amd64/arm64/both), and your region
# Wait for AMI copy to complete
```

The generated template exceeds the 51,200 byte limit for inline `--template-body`, so you must upload it to S3 first:

```bash
# Upload template to S3 (create bucket if needed)
aws s3 mb s3://my-cf-templates-bucket --region us-west-2
aws s3 cp jambonz-large-us-west-2-amd64.yaml s3://my-cf-templates-bucket/jambonz-large.yaml

# Deploy using --template-url
aws cloudformation create-stack \
  --stack-name jambonz-large \
  --template-url https://my-cf-templates-bucket.s3.us-west-2.amazonaws.com/jambonz-large.yaml \
  --capabilities CAPABILITY_IAM CAPABILITY_NAMED_IAM \
  --region us-west-2 \
  --parameters \
    ParameterKey=KeyName,ParameterValue=my-keypair \
    ParameterKey=AllowedSshCidr,ParameterValue=203.0.113.10/32 \
    ParameterKey=URLPortal,ParameterValue=my-domain.example.com
```

## Monitor Stack Creation

Wait for the stack to complete (this may take 15-20 minutes due to Aurora and ElastiCache):

```bash
aws cloudformation wait stack-create-complete --stack-name jambonz-large --region us-west-2
```

Or check status manually:

```bash
aws cloudformation describe-stacks --stack-name jambonz-large --region us-west-2
```

## Get Stack Outputs

```bash
aws cloudformation describe-stacks \
  --stack-name jambonz-large \
  --region us-west-2 \
  --query 'Stacks[0].Outputs'
```

Outputs include:
- **WebPortalURL** - URL to access the jambonz web portal
- **WebServerIP** - Public IP address of the Web server (for DNS records; `single-instance` only)
- **WebLoadBalancerDnsName** - DNS name of the web ALB (for DNS records; `autoscaling-alb` only)
- **SipServerIP** - Public IP address of the SBC SIP server (for SIP traffic)
- **RtpServerIP** - Public IP address of the SBC RTP server (for RTP traffic)
- **WebPortalUsername** - Admin username (always `admin`)
- **WebPortalPassword** - Initial admin password (the stack's unique ID, the last part of its stack ID)
- **GrafanaUsername** - Grafana username (always `admin`)
- **GrafanaPassword** - Initial Grafana password (always `admin`)

## Post-install steps

### Create DNS records

After the stack is created, create the following DNS A records:

**Pointing to WebServerIP:**
- `my-domain.example.com`
- `api.my-domain.example.com`
- `grafana.my-domain.example.com`
- `homer.my-domain.example.com`
- `public-apps.my-domain.example.com`

With `autoscaling-alb`, point the same names at **WebLoadBalancerDnsName** instead: a
Route 53 alias record for the domain itself (or a CNAME if it is a subdomain of a zone you
manage elsewhere), and CNAME records for the subdomains.

**Pointing to SipServerIP:**
- `sip.my-domain.example.com`

### Enable HTTPS for the portal

`single-instance` only - with `autoscaling-alb` the load balancer already serves HTTPS.
SSH into the Web server and install TLS certificates:

1. `ssh -i <yuour-ssh-keypair> jambonz@<WebServerIP>` - ssh into the server
2. `sudo certbot --nginx` - generate TLS certs
3. `cd ~/apps/webapp && vi .env` - edit the VITE_API_BASE_URL param to use https
4. `npm run build && pm2 restart webapp` - restart the webapp under https

### Enable SIP over TLS and WSS

SIP over TLS (port 5061) and SIP over secure WebSocket (WSS, port 8443) need a certificate for the
name your carriers and SIP clients connect to, for example `sip.<URLPortal>`. Get it from any
source (certbot, your CA), then store it in SSM Parameter Store, in the stack's region, as three
SecureString parameters:

```bash
aws ssm put-parameter --region us-west-2 --type SecureString \
  --name /jambonz/jambonz-large/sbc/TLS_PRIVKEY --value file://privkey.pem
aws ssm put-parameter --region us-west-2 --type SecureString \
  --name /jambonz/jambonz-large/sbc/TLS_CERT --value file://cert.pem
aws ssm put-parameter --region us-west-2 --type SecureString \
  --name /jambonz/jambonz-large/sbc/TLS_CHAIN --value file://chain.pem
```

The path is `/jambonz/<stack-name>/sbc`; you can create the parameters before the stack. At boot,
each SIP server installs the certificate and turns on TLS and WSS. Without the parameters, SIP runs over UDP
and TCP only. If they are incomplete, the key does not match the certificate, or the certificate
has expired, each SIP server logs the reason in `/var/log/cloud-init-output.log` and starts without TLS.
A value over 4 KB needs `--tier Advanced`.

To add or renew the certificate on a running stack, update the parameters (add `--overwrite`),
then either:

- **Replace the SIP server instances one at a time.** The Auto Scaling group lets the instance's
  calls in progress finish before terminating it, and its replacement installs the new certificate.
  While an instance drains it turns away new calls, so with a single SIP server, new calls fail until
  the replacement takes over its Elastic IP:

  ```bash
  aws autoscaling terminate-instance-in-auto-scaling-group --region us-west-2 \
    --instance-id <instance-id> --no-should-decrement-desired-capacity
  ```

- **Or apply it in place** on each SIP server. This drops the calls in progress on that server:

  ```bash
  sudo /usr/local/bin/jambonz-sip-tls.sh /jambonz/jambonz-large/sbc us-west-2 && sudo systemctl restart drachtio
  ```

The parameters are yours: deleting the stack does not delete them.

#### Or let each SBC get a Let's Encrypt certificate (`EnableTLS`)

If the SIP domain's DNS zone is in Route 53 in this account, set `EnableTLS=true` with `SipDomain`,
`CertEmail` and `SipHostedZoneId`. At boot each SBC runs `drachtio_tls.sh` from the AMI: certbot
gets a certificate for `SipDomain` and `*.SipDomain` through a Route 53 DNS-01 challenge, then
renews it automatically. The certificate is cached under `TlsCertParamPrefix/<SipDomain>/` in
Parameter Store, so replacement SBCs reuse it instead of using up Let's Encrypt's limit of 5
duplicate certificates per week. When `EnableTLS` is true, the `/jambonz/<stack-name>/sbc`
parameters above are ignored. `SipDomain` is also written to the database as the SIP domain.

#### Mutual TLS on outbound calls (`EnableMtls`)

Some carriers require the SBC to present a client certificate. Store a private CA in Parameter
Store (the certificate as a String, the key as a SecureString) and set `EnableMtls=true` with
`MtlsCaCertParam` and `MtlsCaKeyParam`. `EnableTLS` must also be true. At boot, each SBC runs
`drachtio_mtls.sh`: it signs a one-year client certificate with its own key, adds it to drachtio,
and renews it weekly. Give the carrier the CA certificate, never the key. Every SBC can read the
CA key, and anyone who has it can issue certificates the carrier will accept.

#### Turning `EnableTLS` or `EnableMtls` on or off for a running stack

Both scripts run only when an instance first boots, so a stack update changes nothing on the SBCs
that are already running. Replace them after the update: on medium and large, terminate each
SBC in its Auto Scaling group, one at a time. On mini, run the two commands from the user data by
hand, because replacing the instance would delete its database. When turning a feature off on mini,
also stop its renewal timer: `sudo systemctl disable --now drachtio-tls-renew.timer` (or
`drachtio-mtls-renew.timer`). A replaced SBC never has them.

## First time login

Now log into the portal for the first time.

The user is 'admin' and the password will have been listed as part of the outputs above (it is set initially to the stack's unique ID, the last part of its stack ID). You will be prompted to change the password on first login.

## Acquiring a license

When you log in for the first time, you will notice a banner at the top of the portal indicating that the system is unlicensed. Click on the link in the message to go to the Admin settings panel where you can paste in a license key.

To acquire a license key go to [licensing.jambonz.org](https://licensing.jambonz.org), create an account and purchase a license or request a trial license.

## Delete the Stack

```bash
aws cloudformation delete-stack --stack-name jambonz-large --region us-west-2
```

Note that the RDS cluster has delete protection enabled, so you will need to disable that or else you will need to delete the cluster manually.

**Note:**
- The Elastic IPs have a `Retain` deletion policy and will not be deleted with the stack. You can manually release them after the stack is deleted.
- The Aurora database has deletion protection enabled. You must disable it before deleting the stack.
- CloudFormation takes a final snapshot of the Aurora cluster when the stack is deleted, and keeps
  the `<stack-name>-encryption-secret` Secrets Manager secret with it. A restored snapshot needs
  that secret to read the stored vendor credentials. Delete both once you no longer need the data.
  The secret also blocks creating a new stack with the same name until it is deleted.
- The database audit log group (`/aws/rds/cluster/<stack-name>-aurora-mysql-cluster/audit`, connections
  only) is also kept, and expires on the `CloudwatchLogRetention` schedule.

## SSH Access

Connect to any instance as the `jambonz` user:

```bash
# Web server
ssh -i /path/to/keypair.pem jambonz@<WebServerIP>

# SBC SIP server
ssh -i /path/to/keypair.pem jambonz@<SipServerIP>

# SBC RTP server
ssh -i /path/to/keypair.pem jambonz@<RtpServerIP>
```

## Session Manager access

Set `EnableSessionManager=true` to reach the servers through AWS Systems Manager Session Manager,
with or without SSH. It is off by default, and a stack with it off is built exactly as before.

When it is on, the stack:

- starts the SSM agent on every server at boot (the agent ships in the images, disabled);
- attaches the AWS managed policy `AmazonSSMManagedInstanceCore` to every instance role;
- lets you leave `KeyName` and `AllowedSshCidr` blank. Blank `KeyName` launches every server with no
  key pair; blank `AllowedSshCidr` creates no SSH rule. Supply both if you also want SSH.

```bash
aws ssm start-session --target <instance-id>
```

What you provide in the account:

- IAM permission for your operators to start sessions (`ssm:StartSession`), scoped to these servers.
- Session logging to CloudWatch Logs or S3, if you want it: an account-level Session Manager preference.
- A route from every server to the Systems Manager endpoints, through the internet or through VPC
  interface endpoints for `ssm`, `ssmmessages` and `ec2messages`.
- If you set `PermissionsBoundaryArn`, a boundary that allows the actions in `AmazonSSMManagedInstanceCore`.

The agent is in jambonz AWS images built after it was added to the image build. On an older image the
boot script logs a warning and carries on, and Session Manager does not work on that server.

## Private subnets

By default every tier sits in the two public subnets and is protected by security groups. Set
`PrivateSubnets=true` to move everything that does not face the internet into private subnets:

| Tier | Subnets |
|------|---------|
| SBC SIP and SBC RTP servers | public (carriers must reach them) |
| Web load balancer | public |
| Web servers, feature servers, monitoring server, recording servers | private |
| Aurora and Redis | private |

Servers in the private subnets have no public address and no route in from the internet.

- **It needs `WebServerDeployment=autoscaling-alb`.** A single web server is reached on its own Elastic IP.
- **Choose it when you create the stack.** Switching it on an existing stack moves the database and
  Redis to other subnets, which replaces them.
- **When the stack creates the VPC** it also creates the two private subnets and a NAT gateway in each
  availability zone. That uses two more Elastic IPs; they are listed in the `NatGatewayIPs` output, and
  are the source addresses your webhooks and vendors will see. NAT gateways charge for every GB
  they process, and with private subnets all feature-server traffic to webhooks and speech
  vendors goes through them. A 16 kHz linear16 stream to a speech vendor is about 115 MB an
  hour; at the us-east-1 price of $0.045 per GB that is about half a cent per stream-hour, or
  roughly $3,700 a month for 1,000 streams running around the clock. That is on top of the
  usual data transfer out, which you pay either way.
- **In an existing VPC** (`ExistingVpcId`), set `ExistingPrivateSubnetIds` to two private subnets in the
  same availability zones as `ExistingSubnetIds`, and provide their route out yourself. Every server
  must reach AWS service endpoints at boot, and the feature servers must reach your webhooks and
  speech vendors.
- **Reaching the private servers.** They cannot be reached by SSH from outside the VPC. Use
  `EnableSessionManager=true`, or connect from a VPN or bastion inside the VPC whose address
  range `AllowedSshCidr` covers. Hopping through an SBC server does not work: no rule lets one
  server reach another on port 22, and adding one would give the internet-facing tier a path
  to SSH on every server.

## Ports

### SBC SIP Server

| Port | Protocol | Service |
|------|----------|---------|
| 22 | TCP | SSH |
| 5060 | UDP/TCP | SIP |
| 5061 | TCP | SIP TLS |
| 8443 | TCP | SIP WSS |
| 2775 | TCP | SMPP |
| 3550 | TCP | SMPP TLS |

### SBC RTP Server

| Port | Protocol | Service |
|------|----------|---------|
| 22 | TCP | SSH |
| 40000-60000 | UDP | RTP |

### Web Server

| Port | Protocol | Service |
|------|----------|---------|
| 22 | TCP | SSH |
| 80 | TCP | HTTP (nginx) |
| 443 | TCP | HTTPS (nginx) |
| 3000 | TCP | API Server |

### Monitoring Server

| Port | Protocol | Service |
|------|----------|---------|
| 22 | TCP | SSH |
| 3010 | TCP | Grafana |
| 9080 | TCP | Homer |
| 8086 | TCP | InfluxDB |
| 16686 | TCP | Jaeger |

## Database connections

Aurora refuses new connections once `max_connections` is reached. A jambonz process that
cannot open its pool at startup exits, so pm2 restarts it in a loop (`Error: Too many
connections`), and that happens first on the server that was just launched: a scale-out
adds a server that never comes up. Size `max_connections` for the largest the stack will
ever be, not for today.

**Where the connections come from.** Every jambonz process opens its own MySQL pools. A
pool opens connections only as queries need them, but it keeps every connection it has
opened, so under load each pool sits at its limit. The limit applies to each Aurora instance
separately: reader pools connect to the reader and writer pools to the writer. Size it for
all of them together all the same, because when the reader is down or being replaced the
reader endpoint connects to the writer, and every pool then counts against the one limit.
Processes that run "one per vCPU" scale with the instance type.

Connections per server, on the default 4-vCPU instance types:

| Server | MySQL processes and pools | Connections | Formula |
|---|---|---|---|
| Feature server | `feature-server`, one per vCPU: reader pool of 10 | 40 | 10 × vCPUs |
| SBC SIP | `inbound`, one per vCPU: reader 10 + writer 10. `outbound`: reader 10. `sbc-sip-sidecar`: reader 5 + writer 10 | 105 | 20 × vCPUs + 25 |
| SBC RTP | none | 0 | 0 |
| Web, `single-instance` | `api-server`, one per vCPU: three pools of 10 each | 120 | 30 × vCPUs |
| Web, `autoscaling-alb` (each) | `api-server`, one per vCPU: three pools of 5 each | 60 | 15 × vCPUs |
| Recording | `upload_recordings`: pool of 10 | 10 | 10 |

At the smallest size (one of each, single web server) that is about 275. At the Auto Scaling
groups' maximums (4 SIP servers, 8 feature servers, 8 recording servers) it is
4 × 105 + 8 × 40 + 8 × 10 = 820, plus the web tier: 120 for `single-instance`, or 4 × 60 = 240
for `autoscaling-alb` at 4 web servers. That is 940 to 1,060. The default
`DatabaseMaxConnections` of 1200 covers it. If you raise an Auto Scaling group's maximum (the
feature servers' is the `FeatureServerMaxSize` parameter) or choose larger instance types, recompute with the formulas and raise `DatabaseMaxConnections`
to match.

Add headroom on top of the total for admin sessions and for servers that are briefly doubled
up while an Auto Scaling group replaces them (the old one drains while the new one starts).

**Why it is set explicitly.** For Aurora Serverless v2, AWS's default `max_connections` is
fixed by the maximum ACU, not the current one: 135 at 4 ACU, 1000 at 8 ACU, 2000 at 16 ACU.
The template sets it from `DatabaseMaxConnections` instead. Raising it above AWS's default
costs some memory: a much higher value can keep Aurora from scaling all the way down to
`AuroraDBMinCapacity` when idle.

**Changing it on a running stack.** `max_connections` is a dynamic parameter: a new value
takes effect at once, without a reboot, and existing connections are not dropped. The
preferred way is a stack update that changes `DatabaseMaxConnections` (with
`UsePreviousValue` for the other parameters). In an emergency, when servers are already
failing to start, change the parameter group directly:

```bash
REGION=<region>; STACK=<stack-name>
aws rds modify-db-parameter-group --region $REGION \
  --db-parameter-group-name $STACK-aurora-mysql-instance-params \
  --parameters "ParameterName=max_connections,ParameterValue=1500,ApplyMethod=immediate"
```

Then update the stack's `DatabaseMaxConnections` to the same value, so that the template and
the database agree and a later stack update does not put the old value back.

Check that the new value is in force, and how close the database has come to it:

```bash
# ParameterApplyStatus should read in-sync
aws rds describe-db-instances --region $REGION \
  --filters Name=db-cluster-id,Values=$STACK-aurora-mysql-cluster \
  --query 'DBInstances[].DBParameterGroups'

# From a web server, as jambonz_app (password: common/JAMBONES_MYSQL_PASSWORD)
mysql -h <Aurora writer endpoint> -u jambonz_app -p -e \
  "SHOW VARIABLES LIKE 'max_connections'; SHOW GLOBAL STATUS WHERE Variable_name IN ('Threads_connected','Max_used_connections')"
```

The CloudWatch metric `DatabaseConnections` (namespace `AWS/RDS`, dimension
`DBClusterIdentifier`) shows the count over time. An alarm at about 80% of
`max_connections` gives warning before a scale-out fails.

## Database high availability

The Aurora cluster has two Serverless v2 instances: a writer and a reader. The SIP, feature
and recording servers read through the cluster's reader endpoint, so their queries are served
by the reader; `inbound` and `sbc-sip-sidecar` write through the writer endpoint, and the web
servers use the writer for everything. If the writer fails, Aurora promotes the reader, and
both endpoints follow. The reader is in the same promotion tier as the writer, so its capacity
tracks the writer's and it can take over at full load. Expect roughly twice the database
compute cost of a single instance.

The template does not choose the instances' availability zones; Aurora does. After the first
deploy, and after adding the reader to an existing stack, check that the two are in different
zones:

```bash
aws rds describe-db-instances --region $REGION \
  --filters Name=db-cluster-id,Values=$STACK-aurora-mysql-cluster \
  --query 'DBInstances[].[DBInstanceIdentifier,AvailabilityZone]' --output table
```

If they share a zone, the cluster still fails over when an instance fails, but not when the
whole zone does.

**Adding the reader to an existing stack does not move connections that are already open.**
The jambonz processes keep their database connections for as long as they run, and until the
reader was available the reader endpoint led to the writer. Reads move to the reader only as
the SIP, feature and recording processes restart or their instances are replaced. On a new
stack this does not arise: those Auto Scaling groups wait for the reader before they launch.

## Scaling

**Each SIP and RTP server needs its own Elastic IP.** Carriers and customers allow-list these
addresses, so a server never serves from a temporary public IP. The stack creates one EIP per
tier. Before scaling a tier above one server, allocate another EIP with that tier's
`Environment` tag:

```bash
aws ec2 allocate-address --domain vpc --region us-west-2 \
  --tag-specifications 'ResourceType=elastic-ip,Tags=[{Key=Environment,Value=jambonz-large-sbc-sip}]'
```

Use `<stack-name>-sbc-sip` for a SIP server and `<stack-name>-sbc-rtp` for an RTP server, and
publish the new address to your carriers and customers. A new SIP server that finds no free EIP
waits, out of service, until one is free. A new RTP server in that state marks itself unhealthy
and is replaced, again and again, until one is free.

The SIP and RTP servers share one spread placement group, so that no two of them run on the
same hardware. AWS allows 7 running instances per availability zone in a spread group, which
the two tiers' maximums (4 + 4 across two zones) stay within. The feature servers are not in
the group, so their Auto Scaling group's maximum can be raised without meeting that limit.

The SBC SIP, SBC RTP, and Feature Server Auto Scaling Groups can be scaled manually or configured with scaling policies:

```bash
# Scale SBC SIP servers
aws autoscaling set-desired-capacity \
  --auto-scaling-group-name jambonz-large-sbc-sip-autoscaling-group \
  --desired-capacity 2 \
  --region us-west-2

# Scale SBC RTP servers
aws autoscaling set-desired-capacity \
  --auto-scaling-group-name jambonz-large-sbc-rtp-autoscaling-group \
  --desired-capacity 2 \
  --region us-west-2

# Scale Feature servers
aws autoscaling set-desired-capacity \
  --auto-scaling-group-name jambonz-large-feature-server-autoscaling-group \
  --desired-capacity 2 \
  --region us-west-2
```

## Redis failover

Redis runs as a primary and a replica in two availability zones. When ElastiCache fails over,
because the primary or its zone failed or during AWS maintenance, it promotes the replica and
moves the primary endpoint to it. The jambonz servers reconnect to the new primary on their own,
including when the old primary stays up as a replica.
