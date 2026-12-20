---
layout: post
title: PowerDNSの便利さを捨てずにもっとDNS QueryをHandlingしたい
date: 2026-12-20
tags: [雑多, DNS, Network, PowerDNS, MySQL, Advent Calendar]
categorise: 雑多
---

[whywaita Advent Calendar 2026](https://adventar.org/calendars/13082) 20日目です。 

<iframe src="https://adventar.org/calendars/13082/embed" width="620" height="362" frameborder="0" loading="lazy"></iframe>

昨日は y_okada-sanの [Linux の Live Update Orchestrator (LUO) について](https://blog.aiueokayu.com/posts/20261218/) でした。
LUOは自分もAIによるLinuxの脆弱性の増加で検討しないとなぁと思っていた所でめちゃくちゃ良い記事でした。

whywaita先輩のアドベントカレンダーという事で、やっぱり、whywaita先輩に関係する事でBlog記事を書きたいなぁと思い、とりあえず何が関わるのか本人に確認してみました。

<blockquote class="twitter-tweet"><p lang="ja" dir="ltr">@Kawakami_Kento AI teammateとLLM workflowとAI penetrationやってます！</p>&mdash; why/橘和板 (@whywaita) <a href="https://x.com/whywaita/status/2124345772619800964?ref_src=twsrc%5Etfw">November 22, 2026</a></blockquote>
<script async src="https://platform.x.com/widgets.js" charset="utf-8"></script>

whywaita先輩は、最近はAI周りのお仕事をしているようです。
インフラ領域からAI領域まで広い範囲をカバーして相変わらず、便利人材のようです。

最近はAI Agentが人間に代わって様々な作業を実施してくれるようになりました。
人間が寝ている間にもAI Agentは働き続けます。
当然、人間が寝ている間にも名前解決が必要になります。
これは大変ですね。DNS権威サーバの性能が心配になってきました。

という事で、今回はDNS権威サーバを高速化していきます。

# 背景

[PowerDNS](https://www.powerdns.com/powerdns-authoritative-server)は自由なバックエンドを開発する事が出来るオープンソースのDNS Protocolのフロントエンド実装になります。
Authoritative Serverは、MySQLやPostgreSQLなどをバックエンドとして利用できます。
Database以外にもPipeやRemoteなど自由にKey-valueストアとしてのFunctionを実装するだけで好きに応答するDNS権威サーバを実装する事が出来ます。

今回はそのなかでもDatabase BackendのMySQLを中心に考えて行きます。
PowerDNSはMySQLをBackendとする事で、管理者がAPI経由でZoneの作成やレコードの操作を実施する事が出来ます。
また、PoweradminやPowerDNS-Adminを利用する事で、Web UIからDNSレコードを管理する事も出来ます。

と、このようにDNS権威サーバをプログラマブルで分かり易いUIで簡単に構築したい場合には、大変便利なOSSになっています。

しかし、PowerDNSを権威サーバとして利用する上で1つ大きな課題があります。
それが、Performanceです。

MySQLをBackendとして構築したPowerDNSは、DNS Queryの度にBackendであるMySQLにSQL Queryを発行して応答を行います。
特に、NXDOMAINの応答が遅いです。
これはNXDOMAINの応答には以下の手続きが必要なためです

1. Zoneの確認
1. 対象レコードの検索
1. ワイルドカードレコードの検索
1. 親ノードの確認
1. ワイルドカードレコードの検索
1. ....
1. 委任・不存在の確認
1. SOAレコードの作成のためのZone情報の取得

という回数のSQL Queryを発行する必要があります。
NOERRORの応答ですと、Zoneの確認をしてデータの取得をするだけの2回のQueryを実行するだけでよいですが、NXDOMAINで最低でも6回のSQL Queryを実行する必要があります。
さらに複数のLabelが存在するDNS Queryであった場合にはそのLabelの数だけSQL Queryが増え遅くなります。

PowerDNSは大変便利なOSSなので、PowerDNSの便利さを享受したままもっとPerformanceを改善したいですね。
きっと、whywaita先輩もそう思っているはずです。


# 実装

という事で、whywaita先輩を想って実装をして行きます。
まず、これまでに話したPowerDNSの便利さとはいったい何なのか？について考えて行きたいと思いますが、考えるわけもなくほぼほぼ一目で分かりますね。
PowerDNSの便利さとは、MySQLのSchemaですね。

今回の構成ではPoweradminはMySQLに直接接続しますし、PowerDNS-AdminはPowerDNSのREST APIを経由してレコードを操作します。
という事は、管理用にPowerDNSとMySQLをそのまま残しておけば、外からのDNS Queryに応答するのは誰でも良いのではないでしょうか。

という事で実装したのが [kimitoboku/pdns-accelerator: Experimental implementation for accelerating PowerDNS Authoritative Server](https://github.com/kimitoboku/pdns-accelerator) です。
whywaita先輩の事を思ってDeepSeek V4.1 Flashと一緒に実装されました。


## Architecture

今回は、PowerDNSのMySQL Backendとして動作するMySQLをそのまま利用出来る構成にします。

このMySQLを維持したまま性能を上げると思うと、真っ先に思い浮かぶ、MySQLを高速に利用する方法、Handler APIですね。
という事で、MySQLのHandler APIを利用して、どの程度高速化が可能なのか実験してみようと思います。

今回比較するMySQLを使った2つの構成を並べると以下のようになります。

```mermaid
flowchart LR
    DNS["DNS client"]
    subgraph Standard["PowerDNS"]
        PDNS["PowerDNS<br/>gmysql backend"] -->|"SQL"| MYSQL[("MySQL")]
    end
    subgraph Handler["pdns-accelerator"]
        AUTH["auth-server<br/>Rust"] -->|"Unix Domain Socket"| PLUGIN["pdns_handler<br/>C++ plugin in mysqld"]
        PLUGIN -->|"Handler API"| INNO[("InnoDB")]
    end
    DNS --> PDNS
    DNS --> AUTH
```

RustでDNS権威サーバを実装し、Unix Domain Socket経由でMySQLの中で動作するC++のPluginと通信します。
このPluginがHandler APIを利用してInnoDBからレコードを取得します。
DNSの実装には [NLnetLabs/domain](https://github.com/NLnetLabs/domain) を利用します。

Unix Domain Socketを利用しているのでMySQLとDNS権威サーバ実装が同じサーバで動作する必要があり少し不安に感じる方も居るかも知れないですが、そこはMySQLの機能で解決します。
とはいっても、MySQLのReplicaを利用するだけです。
PowerDNS系のUIでMySQLのPrimaryサーバを管理して、DNS権威サーバにあるMySQLをReplicaにする事でDNS権威サーバの冗長構成をとる事が出来ます。
また、DebeziumなどのCDCツールを利用することで、KafkaなどのMQを利用したmirrorの作成も可能です。
地理的に広く分散した場所で冗長構成をとりたい場合には、CDCツールを利用するのが良いかと思います。

```mermaid
flowchart TB
    subgraph Clients["Clients"]
        DNS["DNS clients<br/>UDP / TCP"]
        Admin["Operator<br/>browser"]
    end

    subgraph PrimaryHost["Host A: Primary / management host"]
        PA["Poweradmin<br/>web UI :8080"]
        PDNS["PowerDNS 5.0.10<br/>gmysql authority<br/>DNS :5354 / API :8081"]
        MYSQL_P[("MySQL Primary<br/>pdns + poweradmin DBs<br/>log_bin=ON / GTID / ROW")]
    end

    subgraph ReplicaHost["Host B: DNS read-replica host"]
        MYSQL_R[("MySQL Replica<br/>read-only<br/>pdns schema + reverse-name index")]
        PLUGIN_R["C++ pdns_handler plugin<br/>inside replica mysqld<br/>worker THDs / snapshots"]
        SOCK_R["UDS<br/>/run/pdns/handler.sock"]
        AUTH_R["auth-server<br/>Handler API mode<br/>--handler-socket<br/>DNS :5356"]
    end

    Admin --> PA
    PA -->|"SQL writes<br/>poweradmin DB + pdns DB"| MYSQL_P
    PA -->|"PowerDNS REST API"| PDNS
    PDNS -->|"gmysql reads/writes"| MYSQL_P

    DNS --> PDNS
    DNS --> AUTH_R

    MYSQL_P -->|"MySQL replication<br/>binlog / GTID<br/>async or semi-sync"| MYSQL_R
    AUTH_R -->|"handler-protocol<br/>RESOLVE_CONTEXT"| SOCK_R
    SOCK_R --> PLUGIN_R
    MYSQL_R --- PLUGIN_R
    PLUGIN_R -->|"Handler API index seeks<br/>domains / records"| MYSQL_R
```

## MySQL Handler API

MySQLのHandler APIはMySQLのSQL LayerとStorage Layerを接続するために利用されるAPIです。
C++の抽象クラス handler として定義されています。

```mermaid
flowchart TB
    subgraph SQL["SQL層"]
        OPT["Optimizer<br/>統計とコストで計画"]
        EXE["Executor<br/>行を1件ずつ要求"]
        TRX["トランザクション<br/>commit / rollback"]
    end

    subgraph API["Handler API"]
        H["handler<br/>オープンしたテーブルごと：行操作"]
        HT["handlerton<br/>エンジンごとに1つ"]
    end

    subgraph SE["ストレージエンジン（handlerのサブクラス）"]
        INNO["ha_innobase"]
        MYISAM["ha_myisam"]
        HEAP["ha_heap"]
        CUSTOM["自作エンジン"]
    end

    DATA[("データファイル / メモリ / 外部ストレージ")]

    OPT --> H
    EXE --> H
    TRX --> HT
    API --> SE
    SE --> DATA
```

InnoDBなどのStorage Engineは、このクラスを継承して実装されています。
そのため、このHandler APIを利用する事で、InnoDBなどのStorage Engineを直接利用可能です。
レコードの検索・挿入・更新・削除、インデックス走査などの操作を抽象化して利用可能です。

```mermaid
flowchart TB
    OPEN["ha_open()<br/>テーブルを開く"] --> LOCK["ha_external_lock()<br/>F_RDLCK / F_WRLCK"]

    LOCK --> R1
    LOCK --> I1
    LOCK --> W1

    subgraph SCAN["全件スキャン"]
        R1["ha_rnd_init()"] --> R2["ha_rnd_next()"]
        R2 -->|"EOFまで繰り返し"| R2
        R2 --> R3["ha_rnd_end()"]
    end

    subgraph INDEX["インデックス検索"]
        I1["ha_index_init()"] --> I2["ha_index_read_map()"]
        I2 --> I3["ha_index_next()"]
        I3 -->|"範囲の終わりまで"| I3
        I3 --> I4["ha_index_end()"]
    end

    subgraph WRITE["書き込み（更新・削除は読取後）"]
        W1["ha_write_row()<br/>ha_update_row()<br/>ha_delete_row()"]
    end

    R3 --> UNLOCK["ha_external_lock(F_UNLCK)"]
    I4 --> UNLOCK
    W1 --> UNLOCK
    UNLOCK --> CLOSE["ha_close()<br/>キャッシュ破棄時"]
```

つまり、MySQLのSQL Layerをバイパスして利用する事が出来ます。
SQL Layerは汎用のインターフェイスになっているので、DNS Queryのためだけに必要なLookupさえ出来れば良いので今回の最適化に悪い選択肢ではないです。


`pdns-accelerator` では以下のようにUnix Domain Socket経由で利用しています。

```mermaid
sequenceDiagram
    autonumber
    participant C as DNS client
    participant T as auth-server<br/>auth-transport
    participant E as auth-engine
    participant H as handler-client
    participant P as C++ pdns_handler<br/>inside mysqld
    participant DB as InnoDB<br/>domains / records

    C->>T: DNS query<br/>UDP / TCP
    T->>E: QueryContext
    E->>H: resolve_context
    H->>P: RESOLVE_CONTEXT over UDS<br/>bounded frame / deadline
    P->>P: enqueue to worker queue

    P->>DB: BEGIN<br/>REPEATABLE READ<br/>WITH CONSISTENT SNAPSHOT
    P->>DB: zone candidate seek<br/>domains.name_index

    alt no matching zone
        P-->>H: NOT_AUTHORITATIVE
        H-->>E: NotAuthoritative
        E-->>T: REFUSED
    else authoritative zone
        P->>DB: record candidate seek<br/>records.nametype_index
        P->>DB: optional glue / DNSSEC / descendant check
        DB-->>P: bounded rows
        P->>DB: COMMIT<br/>release MDL
        P-->>H: OK + ResolutionContext
        H-->>E: facts
        E-->>T: response plan
    end

    T-->>C: DNS response
```



ここで嬉しいのは、SQLの処理を省けるのに加えて、MySQLとのやりとりも減らせる事です。
Zoneを探すのも、親をたどってワイルドカードを探すのも、まとめてPluginの中でやってしまいます。
なので、Labelがいくつあっても、DNS権威サーバとPluginの間は `RESOLVE_CONTEXT` の1往復で済みます。

## MySQL Handler APIの利用方法

実装は `mysql-plugin/adapter/src/mysql_reader.cc` の `bool MysqlWorker::resolve` を見るのが分かり易いです。
というか、基本的にHandler APIのInterfaceを利用して、Tableを手動で指定する、Indexを読み取るという事を実施しているだけです。

indexの検索には `ha_index_init` でindex利用の初期化を実施し、 `ha_index_read_map` でindexの検索を実施し、見つかれば、 `ha_index_end` を利用してindexの利用を終了する。
という形で利用出来ます。

- `ha_index_init` でまず利用するindexを指定して探索のためのseekを初期化します。
- `ha_index_read_map` では検索に利用するKeyを渡し、マッチしたらそのデータを読み、マッチしなければエラーコードを返します。
- `ha_index_end` で利用の終了を宣言できます。

PowerDNSのMySQL Backendには `domains` に `name_index` が、`records` に `nametype_index` があるので、それぞれを利用します。

例えば、`domains` から `example.com` というZoneを探す場合は以下のようになります。

```cpp
     // 1. フィールドとインデックス取得
     Field *name_field = find_field(table, "name");
     int index = find_index(table, "name_index");
     KEY *key_info = table->key_info + index;

     // 2. キー生成: record[0] に値を入れて key_copy
     table->use_all_columns();
     if (store_name_field(name_field, "example.com", error) != true) return false;
     std::vector<uint8_t> key(key_info->key_length);
     uint prefix_len = key_info->key_part[0].store_length;
     key_copy(key.data(), table->record[0], key_info, prefix_len);

     // 3. 開始 → seek
     int err = table->file->ha_index_init(index, false);
     if (err != 0) return false;

     err = table->file->ha_index_read_map(table->record[0], key.data(), 1,
                                          HA_READ_KEY_EXACT);

     // 4. 同じキー/prefix の行を順に読む
     while (err == 0) {
       // record[0] の Field を読む
       err = table->file->ha_index_next_same(table->record[0], key.data(),
                                             prefix_len);
     }
     int end_err = table->file->ha_index_end();
     if ((err != HA_ERR_END_OF_FILE && err != HA_ERR_KEY_NOT_FOUND) ||
         end_err != 0) {
       error = "index scan failed";
       return false;
     }
```

実際の実装では、ワイルドカードなどに対応するために `ha_index_read_map` をlabelをたどりながら実施したりします。


## 子孫のレコードを探す

ちなみに、NXDOMAINを返すためにもう1つ小細工をしています。

例えば、`www.dev.example.com` にAレコードがあって、`dev.example.com` 自体には何もレコードがないとします。
この時、`dev.example.com` のAレコードを聞かれたらNXDOMAINを返しても良いでしょうか？

残念ながら、子孫に `www.dev.example.com` が居るので `dev.example.com` という名前は存在します。
こういうノードをEmpty Non-Terminalと呼びます。今回の例ではNOERRORでAnswerは空になります。

さて、`records` に `dev.example.com` の行がない場合、どうやって子孫を探しましょうか。
`.dev.example.com` で終わる名前を探したいのですが、後方一致だと普通にB-treeのIndexを使うのは難しいですね。

という事で、名前をひっくり返します。

```sql
ALTER TABLE records
  ADD COLUMN name_reversed VARCHAR(255)
    GENERATED ALWAYS AS (REVERSE(name)) STORED,
  ADD INDEX domain_id_name_reversed (domain_id, name_reversed);
```

`www.dev.example.com` をひっくり返すと `moc.elpmaxe.ved.www` になります。
あとは同じZoneの中で `moc.elpmaxe.ved.` から始まる名前が1件でも見つかれば良いので、前方一致でIndexが使えます。
Generated ColumnなのでPowerDNSやPoweradminがレコードを更新するとMySQLが勝手にひっくり返してくれます。便利ですね。

このIndexがなくても動作しますが、その場合は子孫を探すためにZone内のレコードを走査する事があります。
今回のBenchmarkではHandler側のMySQLにこのColumnとIndexを追加しています。
(Index作成しただけで、Poweradminなども使えるので許して下さい。MySQLの実体は変わってないです。)

# Benchmark

Benchmarkは以下の環境で実行します。

| Item | Capture value |
|---|---|
| Hostname | `sparkunn` |
| OS / architecture | Ubuntu 24.04.5 LTS (Noble Numbat), aarch64 |
| Kernel | `Linux 7.0.0-1027-nvidia #28~24.04.1-Ubuntu SMP PREEMPT_DYNAMIC Thu Dec 3 01:49:45 UTC 2026` |
| CPU | ARM 20 logical CPUs (1 thread/core, 1 socket, no SMT): 10x Cortex-X925 up to 3900 MHz + 10x Cortex-A725 up to 2808 MHz |
| CPU caches | L1d 1.3 MiB (20 instances), L1i 1.3 MiB (20 instances), L2 25 MiB (20 instances), L3 24 MiB (2 instances) |
| NUMA | 1 node (`0-19`) |
| Memory | 121 GiB RAM, 15 GiB swap; at capture: 6.2 GiB used, 107 GiB free, 115 GiB available |
| Server CPU set | CPUs `5-9` (PowerDNS/handler/memory targets and both MySQL containers) |
| Loader CPU set | CPUs `0-4,10-19` |
| Container/runtime | Docker Engine 29.6.2, Compose v5.2.0, containerd v2.2.5, runc 1.3.6 |
| Build/load tools | Rust/cargo 1.95.0, dnsperf 2.14.0 |


ソフトウェアは以下です。

- MySQL: 8.4.13, InnoDB buffer pool 4,697,620,480 bytes (~4.4 GiB),
  `max_connections=500`, `performance_schema=OFF`, `log_bin=OFF`,
  `skip_name_resolve=ON`, `table_open_cache=8000`. 
- dnsperf 2.14.0
- PowerDNS: 5.0.10

Benchmarkとしては以下の条件の比較を実施します。

1. DNS Query全体のNXDOMAINの割合を変化させた場合の性能
2. Kaminsky-style random subdomains queryの性能

DNSの実運用ではもっと様々なシナリオを準備しますが、PowerDNSのQueryの順序を考えた時にQueryの件数が変化するパターンを選んでいます。

比較する対象としては

- PowerDNS
- Handler APIを利用したpdns-accelerator
- NLnetLabs/domainの応答性能を比較するためのin-memory実装

見る物としては、PowerDNSとHandlerの比較が出来れば良いです。
Memoryは実体としてどのくらい性能が出るのかの目安としてベンチマーキングしました。

利用するZoneデータとしては 1,000,000件のA records、4,096件のTXT records (256 Byte, 1,024 Byte, 4,096 Byte, and 16,384 Byteのpayloads)、SOA/NS/nsは1つずつ、 DNSSECはOffです。

今回はBackendまで問い合わせに行った時の性能を見たいので、PowerDNSは `cache-ttl`、`query-cache-ttl`、`negquery-cache-ttl` を全て0にしています。

それぞれの実装を飽和させた時のThroughputを見るため、dnsperfの並列度は以下のように変えています。

| 対象 | Threads | Clients | Outstanding queries |
|---|---:|---:|---:|
| PowerDNS | 8 | 16 | 512 |
| Handler | 4 | 8 | 128 |
| Memory | 4 | 8 | 128 |

各実装で2秒間のWarmupを実施した後、各条件で5秒間の計測を5回実施し、中央値を利用しています。
負荷のかけ方が異なるので、p99 latencyはそれぞれの実装が飽和した時の参考値として見て下さい。

## DNS Query全体のNXDOMAINの割合を変化させた場合の性能

Aレコード100万件のZoneで計測したQPSの中央値は以下です。

| Condition | PowerDNS | Handler | Memory |
|---|---:|---:|---:|
| 0% NXDOMAIN | 21,982 | 115,542 | 606,387 |
| 25% NXDOMAIN | 20,506 | 113,770 | 568,942 |
| 50% NXDOMAIN | 19,141 | 111,957 | 533,935 |
| 75% NXDOMAIN | 18,129 | 110,473 | 502,918 |
| 100% NXDOMAIN | 17,165 | 109,521 | 477,388 |

p99 latency (ms)の中央値は以下

| Condition | PowerDNS | Handler | Memory |
|---|---:|---:|---:|
| 0% NXDOMAIN | 119.8 | 6.6 | 0.2 |
| 25% NXDOMAIN | 157.7 | 7.1 | 0.3 |
| 50% NXDOMAIN | 157.7 | 7.0 | 0.3 |
| 75% NXDOMAIN | 145.4 | 7.4 | 0.3 |
| 100% NXDOMAIN | 149.5 | 7.5 | 0.4 |


0% NXDOMAINの場合、HandlerはPowerDNSと比較して5.3倍、100% NXDOMAINの場合は6.4倍の性能になっています。
PowerDNSは0%から100%の間で21.9%性能が悪化していますが、Handlerは5.2%に留まっています。

## Kaminsky-style random subdomains queryの性能

Kaminsky-style randomの生成として利用するlabelの深さを変化させてQueryを実行します。
Kaminsky-styleの各深さでは、[a-z0-9] の8文字ランダムラベルを指定個数並べ、最後に固定ゾーン z0000.bench.example. を付けています。


たとえばdepth 1では

```
m5r9b2l0.z0000.bench.example. A
1tppcl8h.z0000.bench.example. A
0lz5npa4.z0000.bench.example. A
```

depth 4では

```
i2v535l7.aitsb8iq.kc258e4l.7u8nco4y.z0000.bench.example. A
zq9ariok.f1rvtarc.kqspxitr.gax1f9va.z0000.bench.example. A
x657rdbz.m7mbn94f.v1mcf5uw.mhuu27lr.z0000.bench.example. A
```

depth 8では

```
tvuj58qj.6ejrpb9j.76f6levm.dv0v67ni.jra5niqi.oiydm71z.1ll8tjw9.atibp90g.z0000.bench.example. A
ehf67ybx.pykhdsx0.ey7d4wb9.hommpbze.ljbdhs2w.555tl7ir.4g6bxuah.gecmde0i.z0000.bench.example. A
w59zshjv.qgxcjrw6.w8d100mm.pkqwli5z.oec5evv4.qwm8lhce.nw5oumd5.g4zcf4gg.z0000.bench.example. A
```

が生成されています。
いずれも存在しない名前なので全件 NXDOMAIN になります。

実行結果は以下になります。表の数値はQPS、括弧内はp99 latencyで、いずれも5回の中央値です。

| Condition | PowerDNS | Handler | Memory |
|---|---:|---:|---:|
| Label depth 1 | 17,351 (153.6 ms) | 109,908 (7.1 ms) | 556,883 (0.3 ms) |
| Label depth 4 | 5,714 (380.9 ms) | 83,181 (10.4 ms) | 413,791 (0.5 ms) |
| Label depth 8 | 3,013 (548.9 ms) | 60,768 (11.9 ms) | 278,396 (0.8 ms) |

PowerDNSではDepth-1から8までで82.6%性能が低下しています。
Handlerでは44.7%程度の性能低下に収まっています。

実際の性能としてもDepth-8で約20倍の性能を出す事に成功しました。


## まとめ

という事で、AI時代のwhywaita先輩を想ってPowerDNSのacceleratorの開発を実施してみました。
ひとまず実験的な実装として続けていってみたいと思います。

今後の実装としては

- Unix Domain Socketを介してHandler APIと橋渡しするのではなくそもそもC++でDNSサーバを実装してみる
- MySQLの差分をReadしてIn-Memoryを更新するような構成が作れないか検討して実装してみる

あたりが出来れば面白いかなぁと思っています。
In-memory化に関しては実験コードはあるのですが、差分からのMemory-indexの作成に対応していないのでPowerDNSのデータ更新の反映に時間がかかり使い物にはまだまだならない状態です。
差分だけで作成出来るようにいっそMySQLのbinlogを見た方がいいんじゃない？みたいな気持ちになっています。
それが出来れば30倍の高速化も夢じゃないと思います。
PowerDNSで外からのQueryを直接HandlingするDNS権威サーバを作るのも夢ではないと思います。
(これをPowerDNSと呼ぶのかどうかはもはや未知ですが)

これでwhywaita先輩が今の20倍のAI Agentを動かしても、名前解決の心配はしなくて良さそうですね。
(本当にそうか？)

明日は ねるそぬ-sanです。
アドベントカレンダーの完結も近づいてきていよいよ年の瀬を感じますね。
