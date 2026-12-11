# jambonz Medium CloudFormation Deployment

This directory contains the base CloudFormation template for "jambonz medium" - a scalable multi-tier architecture with separate SBC, Feature Server, and Web/Monitoring components, backed by Aurora Serverless MySQL and ElastiCache Redis. Suitable for production workloads requiring high availability and scalability up to 1,500 concurrent calls.

**Important:** Do not deploy `_jambonz-base-template.yaml` directly. Instead, run `../generate-cf.sh` from the project root to generate a deployable template.

## Architecture

The medium deployment creates:

- **SBC Auto Scaling Group** - Handles SIP/RTP traffic with drachtio and rtpengine
- **Feature Server Auto Scaling Group** - Runs jambonz application logic with FreeSWITCH
- **Web/Monitoring Server** - Hosts the portal, API, Grafana, Homer, and Jaeger
- **Aurora Serverless v2** - MySQL database cluster
- **ElastiCache** - Redis cluster for caching and pub/sub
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
| `KeyName` | EC2 Key Pair name for SSH access | (required) |
| `URLPortal` | DNS name for the portal | (required) |
| `EnablePcaps` | Enable PCAPs for SIP traffic | (required) |
| `InstanceTypeSbc` | EC2 instance type for SBC servers | c5n.xlarge |
| `InstanceTypeFeatureServer` | EC2 instance type for Feature servers | c5n.xlarge |
| `InstanceTypeWebMonitoring` | EC2 instance type for Web/Monitoring server | c5n.xlarge |
| `ElastiCacheNodeType` | ElastiCache node type | cache.t3.medium |
| `AuroraDBMinCapacity` | Aurora Serverless min ACU | 0.5 |
| `AuroraDBMaxCapacity` | Aurora Serverless max ACU | 4 |
| `DatabaseMaxConnections` | `max_connections` on the Aurora instance; see [Database connections](#database-connections) | 700 |
| `AllowedSshCidr` | **Required.** CIDR allowed to SSH to the instances: your admin IP as `x.x.x.x/32`, or your VPN range | (none) |
| `AllowedHttpCidr` | CIDR for HTTP/HTTPS access | 0.0.0.0/0 |
| `AllowedSbcCidr` | CIDR for SIP/RTP access | 0.0.0.0/0 |
| `AllowedSmppCidr` | CIDR for SMPP access | 0.0.0.0/0 |
| `VpcCidr` | CIDR range of the VPC. When using an existing VPC, set this to that VPC's CIDR | 172.20.0.0/16 |
| `ExistingVpcId` | Optional. Blank creates a new VPC; set to a `vpc-...` id to deploy into a VPC you already have | (blank) |
| `ExistingSubnetIds` | Optional. Required when `ExistingVpcId` is set: exactly two public subnet ids in different AZs, comma separated with no spaces | (blank) |
| `MySQLUsername` | Database master (admin) username. Only the web/monitoring server uses it, at first boot, to create the schema. The applications log in as `jambonz_app` (see [Database logins](#database-logins)) | admin |
| `Cloudwatch` | Enable CloudWatch logging | true |
| `CloudwatchLogRetention` | Days to retain CloudWatch logs (1–365). Enforced on the log groups: a shorter value deletes older events. SOC 2 typically expects ≥ 90 | 90 |
| `KrispApiKey` | Optional Krisp API key for noise isolation and turn-taking (contact support@jambonz.org for info) | (none) |
| `AicApiKey` | Optional ai-coustics SDK license key for the aicoustics noise isolation and VAD vendors (obtain from ai-coustics) | (none) |
| `EnableEBSEncryption` | Encrypt all EBS volumes | no |
| `EnableOpenTelemetry` | Enable OpenTelemetry tracing (Cassandra, Jaeger). Increases resource usage | false |
| `DbCachingTTS` | Seconds to cache DB query results (0=no caching) | 0 |
| `RecordingInstanceType` | EC2 instance type for Recording servers | (region default) |
| `WebMonitoringDiskSize` | Disk size in GB for Web/Monitoring server | 200 |

> **Instance type / architecture:** the `Architecture` parameter (dropdown, default `amd64`)
> selects both the AMIs and the instance-type defaults for every role. Its allowed values are
> the architectures whose AMIs `generate-cf.sh` copied — pick "both" there to make it
> selectable at deploy time. The `InstanceType*` defaults shown above (`c5n.xlarge`) are the
> amd64 defaults; leave them blank to use the architecture- and region-optimized default.
> arm64 (Graviton) uses `c7g.xlarge` (or `t4g`/`c6g` where `c7g` is unavailable), with
> recording servers on the burstable `t4g` tier. If you set an instance type explicitly, match
> it to the selected architecture. arm64 availability is region-dependent — see the top-level
> README.

## Secrets

The stack generates every secret it needs: the two database passwords, the JWT and
encryption secrets, and the credential the feature servers present to the recording servers.
It keeps them in Secrets Manager and copies them into SSM Parameter Store as SecureString
parameters:

| Path | Read by |
|---|---|
| `/jambonz/<stack-name>/common` | every server |
| `/jambonz/<stack-name>/web` | web/monitoring server (the database master password) |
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
| the master user (`MySQLUsername`, default `admin`) | the web/monitoring server, at first boot only | create and migrate the schema, and create `jambonz_app` |

The `jambonz_app` password is `common/JAMBONES_MYSQL_PASSWORD`. The master password is
`web/MYSQL_ADMIN_PASSWORD`, which only the web/monitoring server's role can read; no
application is started with it.

The web/monitoring server creates `jambonz_app` when it first boots, after it has seeded the
schema, so on a new stack the other tiers log connection errors until it has finished
booting.

**Updating a stack created from an earlier release needs a manual step.** Earlier releases
ran every application as the master user. The web/monitoring server is a single instance,
and its boot script does not run again when the stack is updated, so the update does not
create `jambonz_app` by itself. After the update, `common/JAMBONES_MYSQL_PASSWORD` holds the
`jambonz_app` password while every running server is still configured with the master
username, so any process that restarts fails to log in. In one maintenance window, right
after the stack update:

1. On the web/monitoring server, create the login as the master user. This reads both
   passwords from Parameter Store and keeps them off the command line:

   ```bash
   REGION=<region>; STACK=<stack-name>; DBHOST=<Aurora writer endpoint>
   export MYSQL_PWD=$(aws ssm get-parameter --region $REGION --with-decryption \
     --name /jambonz/$STACK/web/MYSQL_ADMIN_PASSWORD --query Parameter.Value --output text)
   APP=$(aws ssm get-parameter --region $REGION --with-decryption \
     --name /jambonz/$STACK/common/JAMBONES_MYSQL_PASSWORD --query Parameter.Value --output text)
   mysql -h $DBHOST -u admin << EOF      # admin, or your MySQLUsername
   CREATE USER IF NOT EXISTS 'jambonz_app'@'%' IDENTIFIED BY '$APP';
   ALTER USER 'jambonz_app'@'%' IDENTIFIED BY '$APP';
   GRANT SELECT, INSERT, UPDATE, DELETE ON jambones.* TO 'jambonz_app'@'%';
   EOF
   unset MYSQL_PWD APP
   ```
2. On the same server, change `JAMBONES_MYSQL_USER` to `jambonz_app` in
   `~/apps/ecosystem.config.js`, then `pm2 restart all --update-env`.
3. Replace the SBC, feature and recording servers (an instance refresh of each auto scaling
   group), so that they boot with the new login.

To rotate the application password later, update `common/JAMBONES_MYSQL_PASSWORD`,
`common/JAMBONES_MYSQL_WRITE_PASSWORD` and `recording/MYSQL_PASSWORD`, run step 1 again, then
restart the applications.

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
`PublicSubnetCIDR` and `PublicSubnetCIDR2` are ignored.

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
- **Both subnets must be public** — each needs a default route (`0.0.0.0/0`) to an internet
  gateway. jambonz needs public IPs for SIP, RTP and the portal, and instances download
  packages from the internet on first boot. Private subnets behind a NAT gateway will not
  work.
- **Auto-assign public IPv4 must be enabled on both subnets, and this failure is silent.**
  The SBC and feature server instances request a public IP explicitly, but the web/monitoring server and the recording servers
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
  auto-scaling groups here can reach 16 instances between them, plus the standalone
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
  to the SBC and feature servers as `JAMBONES_NETWORK_CIDR`, which is how jambonz tells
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
| Aurora MySQL | 3306 | SBC, feature, web/monitoring and recording servers |
| ElastiCache Redis | 6379 | SBC, feature and web/monitoring servers |
| InfluxDB (web/monitoring server) | 8086 | SBC, feature and recording servers |
| SIP capture, HEP (web/monitoring server) | 9060/udp | SBC servers |
| jaeger-collector OTLP (web/monitoring server) | 4318 | feature servers |
| API server (web/monitoring server) | 3000 | feature servers |
| Feature server HTTP | 3000-3009 | web/monitoring server, and the other feature servers (conference start notifications) |
| Feature server SIP | 5060 tcp and udp | SBC servers |
| Feature server RTP | 16000-32000/udp | SBC servers |
| SBC SIP, from inside | 5060 tcp and udp | feature servers and the other SBC servers |
| SBC DTMF events | 22224-22233/udp | the other SBC servers |
| SBC media, from inside | 40000-60000/udp | feature servers and the other SBC servers |

InfluxDB and the SIP capture store have no login in this release, so these rules are what
limits access to them. Grafana, SIP capture retrieval and jaeger-query are used only by
nginx and the API server on the web/monitoring server itself, so nothing else can reach
them.

Rules that earlier releases opened to the whole VPC and that no jambonz component uses from
another server are gone: 3000-3009, 8080, 9090 and 22222-22223/udp on the SBC servers (each
SBC talks to its own rtpengine over loopback), and 3000, 4000, 8088, 9080, 16686 and
14268-14269 on the web/monitoring server. If you run something of your own in the VPC that
connects to one of these services (a database client on a bastion, a Prometheus server that
scrapes drachtio on 9090, an application that calls the API on port 3000 and not through
nginx on 80/443), add a rule for it to the relevant security group after the stack is
created or updated.

### What the stack does and does not touch

It still creates its own security groups, Elastic IPs, database subnet group, cache subnet
group and load balancer, inside your VPC. It does not add, remove or modify any subnet,
route table, route or gateway in your VPC.

One exception on teardown: every Elastic IP carries `DeletionPolicy: Retain`, so
`delete-stack` reaches `DELETE_COMPLETE` and leaves 2 Elastic IPs allocated and billed. Release them
by hand after deleting the stack, or they sit in your account unattached.

## Generate and Deploy

First, generate the CloudFormation template:

```bash
cd ..  # Go to project root
./generate-cf.sh
# Follow prompts to select 'medium', the CPU architecture (amd64/arm64/both), and your region
# Wait for AMI copy to complete
```

The generated template exceeds the 51,200 byte limit for inline `--template-body`, so you must upload it to S3 first:

```bash
# Upload template to S3 (create bucket if needed)
aws s3 mb s3://my-cf-templates-bucket --region us-west-2
aws s3 cp jambonz-medium-us-west-2-amd64.yaml s3://my-cf-templates-bucket/jambonz-medium.yaml

# Deploy using --template-url
aws cloudformation create-stack \
  --stack-name jambonz-medium \
  --template-url https://my-cf-templates-bucket.s3.us-west-2.amazonaws.com/jambonz-medium.yaml \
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
aws cloudformation wait stack-create-complete --stack-name jambonz-medium --region us-west-2
```

Or check status manually:

```bash
aws cloudformation describe-stacks --stack-name jambonz-medium --region us-west-2
```

## Get Stack Outputs

```bash
aws cloudformation describe-stacks \
  --stack-name jambonz-medium \
  --region us-west-2 \
  --query 'Stacks[0].Outputs'
```

Outputs include:
- **PortalURL** - URL to access the jambonz web portal
- **WebServerIP** - Public IP address of the Web/Monitoring server (for DNS records)
- **SbcServerIP** - Public IP address of the SBC server (for SIP traffic)
- **PortalUsername** - Admin username (always `admin`)
- **PortalPassword** - Initial admin password (the stack's unique ID, the last part of its stack ID)
- **GrafanaURL** - URL to access Grafana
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

**Pointing to SbcServerIP:**
- `sip.my-domain.example.com`

### Enable HTTPS for the portal

SSH into the Web/Monitoring server and install TLS certificates:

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
  --name /jambonz/jambonz-medium/sbc/TLS_PRIVKEY --value file://privkey.pem
aws ssm put-parameter --region us-west-2 --type SecureString \
  --name /jambonz/jambonz-medium/sbc/TLS_CERT --value file://cert.pem
aws ssm put-parameter --region us-west-2 --type SecureString \
  --name /jambonz/jambonz-medium/sbc/TLS_CHAIN --value file://chain.pem
```

The path is `/jambonz/<stack-name>/sbc`; you can create the parameters before the stack. At boot,
each SBC installs the certificate and turns on TLS and WSS. Without the parameters, SIP runs over UDP
and TCP only. If they are incomplete, the key does not match the certificate, or the certificate
has expired, each SBC logs the reason in `/var/log/cloud-init-output.log` and starts without TLS.
A value over 4 KB needs `--tier Advanced`.

To add or renew the certificate on a running stack, update the parameters (add `--overwrite`),
then either:

- **Replace the SBC instances one at a time.** The Auto Scaling group lets the instance's
  calls in progress finish before terminating it, and its replacement installs the new certificate.
  While an instance drains it turns away new calls, so with a single SBC, new calls fail until
  the replacement takes over its Elastic IP:

  ```bash
  aws autoscaling terminate-instance-in-auto-scaling-group --region us-west-2 \
    --instance-id <instance-id> --no-should-decrement-desired-capacity
  ```

- **Or apply it in place** on each SBC. This drops the calls in progress on that server:

  ```bash
  sudo /usr/local/bin/jambonz-sip-tls.sh /jambonz/jambonz-medium/sbc us-west-2 && sudo systemctl restart drachtio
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
aws cloudformation delete-stack --stack-name jambonz-medium --region us-west-2
```

Note that the RDS cluster has delete protection enabled, so you will need to disable that or else you will need to delete the cluster manually.

**Note:**
- The Elastic IPs have a `Retain` deletion policy and will not be deleted with the stack. You can manually release them after the stack is deleted.
- The Aurora database has deletion protection enabled. You must disable it before deleting the stack.
- CloudFormation takes a final snapshot of the Aurora cluster when the stack is deleted, and keeps
  the `<stack-name>-encryption-secret` Secrets Manager secret with it. A restored snapshot needs
  that secret to read the stored vendor credentials. Delete both once you no longer need the data.
  The secret also blocks creating a new stack with the same name until it is deleted.

## SSH Access

Connect to any instance as the `jambonz` user:

```bash
# Web/Monitoring server
ssh -i /path/to/keypair.pem jambonz@<WebServerIP>

# SBC server
ssh -i /path/to/keypair.pem jambonz@<SbcServerIP>
```

## Ports

### SBC Server

| Port | Protocol | Service |
|------|----------|---------|
| 22 | TCP | SSH |
| 5060 | UDP/TCP | SIP |
| 5061 | TCP | SIP TLS |
| 8443 | TCP | SIP WSS |
| 40000-60000 | UDP | RTP |

### Web/Monitoring Server

| Port | Protocol | Service |
|------|----------|---------|
| 22 | TCP | SSH |
| 80 | TCP | HTTP (nginx) |
| 443 | TCP | HTTPS (nginx) |
| 3000 | TCP | API Server |
| 9080 | TCP | Homer |

## Database connections

Aurora refuses new connections once `max_connections` is reached. A jambonz process that
cannot open its pool at startup exits, so pm2 restarts it in a loop (`Error: Too many
connections`), and that happens first on the server that was just launched: a scale-out
adds a server that never comes up. Size `max_connections` for the largest the stack will
ever be, not for today.

**Where the connections come from.** Every jambonz process opens its own MySQL pools. A
pool opens connections only as queries need them, but it keeps every connection it has
opened, so under load each pool sits at its limit. The stack has a single Aurora instance:
its reader endpoint and writer endpoint are the same instance, so reader pools and writer
pools all count against the one limit. Processes that run "one per vCPU" scale with the
instance type.

Connections per server, on the default 4-vCPU instance types:

| Server | MySQL processes and pools | Connections | Formula |
|---|---|---|---|
| Feature server | `feature-server`, one per vCPU: reader pool of 10 | 40 | 10 × vCPUs |
| SBC | `inbound`, one per vCPU: reader 10. `outbound`: reader 10. `sbc-sip-sidecar`: reader 5 + writer 10 | 65 | 10 × vCPUs + 25 |
| Web/monitoring | `api-server`, one per vCPU: three pools of 10 each | 120 | 30 × vCPUs |
| Recording | `upload_recordings`: pool of 10 | 10 | 10 |

At the smallest size (one of each) that is about 235. At the Auto Scaling groups' maximums
(4 SBCs, 4 feature servers, 8 recording servers) it is 4 × 65 + 4 × 40 + 120 + 8 × 10 = 620.
The default `DatabaseMaxConnections` of 700 covers that. If you raise an Auto Scaling
group's maximum or choose larger instance types, recompute with the formulas and raise
`DatabaseMaxConnections` to match.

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

# From the web/monitoring server, as jambonz_app (password: common/JAMBONES_MYSQL_PASSWORD)
mysql -h <Aurora writer endpoint> -u jambonz_app -p -e \
  "SHOW VARIABLES LIKE 'max_connections'; SHOW GLOBAL STATUS WHERE Variable_name IN ('Threads_connected','Max_used_connections')"
```

The CloudWatch metric `DatabaseConnections` (namespace `AWS/RDS`, dimension
`DBClusterIdentifier`) shows the count over time. An alarm at about 80% of
`max_connections` gives warning before a scale-out fails.

## Scaling

**Each SBC server needs its own Elastic IP.** Carriers and customers allow-list these
addresses, so a server never serves from a temporary public IP. The stack creates one. Before scaling the
SBC above one server, allocate another EIP with the SBC's `Environment` tag:

```bash
aws ec2 allocate-address --domain vpc --region us-west-2 \
  --tag-specifications 'ResourceType=elastic-ip,Tags=[{Key=Environment,Value=jambonz-medium-sbc}]'
```

The tag value is `<stack-name>-sbc`. Publish the new address to your carriers and customers. A new
SBC that finds no free EIP waits, out of service, until one is free.

The SBC and Feature Server Auto Scaling Groups can be scaled manually or configured with scaling policies:

```bash
# Scale SBC servers
aws autoscaling set-desired-capacity \
  --auto-scaling-group-name jambonz-medium-sbc-sip-autoscaling-group \
  --desired-capacity 2 \
  --region us-west-2

# Scale Feature servers
aws autoscaling set-desired-capacity \
  --auto-scaling-group-name jambonz-medium-feature-server-autoscaling-group \
  --desired-capacity 2 \
  --region us-west-2
```
