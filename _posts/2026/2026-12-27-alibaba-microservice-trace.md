---
layout: paper
title: "Characterizing Microservice Dependency and Performance: Alibaba Trace Analysisのメモ"
date: 2026-12-27
tags: [論文, Cloud, Microservice, Alibaba, SoCC]
categorise: 論文

# 論文情報
paper_title: "Characterizing Microservice Dependency and Performance: Alibaba Trace Analysis"
paper_url: "https://dl.acm.org/doi/10.1145/3472883.3487003"
paper_authors: "Shutian Luo, Huanle Xu, Chengzhi Lu, Kejiang Ye, Guoyao Xu, Liping Zhang, Yu Ding, Jian He, Chengzhong Xu"
paper_venue: "ACM Symposium on Cloud Computing (SoCC '21)"
paper_year: 2021

# 落合フォーマット 6項目
what: |
  productionレベルの大規模なMicroservice clusterを分析した。
  MicroserviceのResponse timeはCPUに影響を受けやすい事が分かったので、そういうスケジューリングを検討するなどの知見を提供した。
  MicroserviceをGraphとして分析してProduction環境でどのような構成になっているのかを調べたりもした(現実のMicroserviceはそんなに深いCall Graphになっていない)。

novelty: |
  既存のベンチマークデータセットなどは、実験用で現実に即していなかった。
  この論文では、AlibabaのMicroserviceを分析する事で、現実のProduction環境のMicroserviceに対する知見を与える。

method: |
  Alibaba内のTracing Platformを利用して、Microserviceを分析した。
  Alibaba規模での分析を行った所が面白い。

validation: |
  分析系なので、ここはあんまり。

discussion: |
  MicroserviceのGraphについては以下の特性を見いだした
  
  - 実行時に変化する事
  - 多くのGraphが木構造のように広がる事
  - Graphの規模はheavy-tail分布に従うこと
  
  また今回の分析でMicroserviceはCPUのneighborの影響に敏感な事が分かった。
  これにより、スケジューリングなどをよりシンプルに設計出来る可能性を示唆している。
  
  今回の分析はサービスと実際に動いているnodeを対応付けた分析は出来ていない。
  一つのNodeを複数のサービスで共有している場合の性能分析や影響などをやっていけるとよいなぁという所。

next_papers: |
  - [Characterizing and synthesizing the workflow structure of microservices in ByteDance Cloud](https://doi.org/10.1002/smr.2467)
    - ByteDanceのmicroserviceの構成の論文。こちらも読んだ方がいいかも。

---

# 本文

Microserviceは呼び出しをEdgeとすると、以下のようなグラフ構造に変換する事が出来る。

![Figure 1: Illustrations of microservices.](https://cdn-ak.f.st-hatena.com/images/fotolife/k/kimitoboku035/20240923/20240923182652.png)

ユーザからの入力はEntering Microservice(図中ではA)でHTTPなどで入力を受け付け、そこから、それぞれのMicroserviceと通信を行う。
MicroserviceにはそれぞれUpstream microservice(UM)とDownstream microservice(DM)がある。
これを図になおしたのが、Figure 1(a)になる。
MicroserviceにはステートレスなServiceとステートフルなServiceに分離出来る。
ステートフルなServiceとしてはDatabaseやMemcachedといったデータを保存するようなサービスがあり、これらは統一されたインターフェースを持つ事が多い。
ステートレスなServiceは、多くのインターフェイスが実装されまたそれが進化をするインターフェイスを提供する傾向がある。
Microserviceの通信には、プロセス間通信(IPC)、RPC、Queueなどを利用した間接通信がある。
IPCやRPCは双方向で通信を行う事が出来るが、間接通信は基本的に一方向の通信になる。

Microserviceのグラフは、間接通信のエッジによって、サービスを分ける事が出来る。
多くの場合で各部分は、call depthは2層で構築され、UMからのCallと、DMへのCallで構成される(Figure 1(b))。
call depth(tiersの数)はCall graphの最も深いcallの長さです。
例えば、Figure 1(a)の場合は5になります。
Response Time(RT)は、UMがDMを呼び出し最終的に応答を受けとるまでの時間を意味します。
間接通信は結果を返さないので、ユーザから見たRTは、そのユーザに関係する処理の時間になります。
これは、ユーザのリクエストの内容によって大きく変化します。
例えば、AlibabaのようなECサイトでは、ユーザがクーポンを保有しているのか、注文を実際に行う場合、などで、大きく変化します。

この論文では、Alibaba Clusterから七日間で約2万件のCall Traceを分析する。
まず、Alibaba Clusterの概要は以下の通りになる。

![Figure 2: Alibaba microservice traces information.](https://cdn-ak.f.st-hatena.com/images/fotolife/k/kimitoboku035/20240923/20240923184527.png)

Alibaba ClusterのMicroserviceは、bare-metal Nodeの上に、Kubernetesを構築して動作している。
オンラインサービス(同期的に実行されるサービス)とオフラインサービスは同じKubernetesのClusterで動作している。
オンラインサービスはMicroserviceはPodとして動作しており、KubernetesがPodとして直接管理している。
オフラインサービスはAlibabaが開発してる[Fuxi](https://dl.acm.org/doi/10.14778/2733004.2733012)というJob管理システムで動作している。
これらのオフラインサービスはKata ContainerのようなVMレベルで分離されたPodで実行される。

Traceの収集はAlibabaの社内のTracing Platformで行われている。
ArchitectureとしてはGoogleのDapperに近いらしい。
収集したデータとしては、一般的なシステムのMetricsやJVMのHeap情報などがContainer毎に収集されている。
Tracingについては、一意なTraceIDをCall Graphで共有して、また、CallのTraceにはRTの情報なども取得している。
また、CallにはMicroserviceのIDも保存している。

MicroserviceのCallの内訳としては、RPCが76%、間接通信(MQ)が23%、IPCは1%の割合で収集された。
Productionサービスでは間接通信(MQ)が無視出来ない割合である事が分かる。

# 感想

通常のPodとSecure Podが同じNodeで動いてるの面白いかもしれない。
取れているデータ的には、Jaegerに近いみたいなので、一般的なTracingと思って良いので、参考にするのも無駄じゃなさそう。
Containerの情報はcAdvisorとかで取れる物っぽそうかな？
