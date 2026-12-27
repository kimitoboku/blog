---
layout: post
title: AlfredとmacOS付属モデルで音声入力するためのツールを作った
date: 2026-12-27
tags: [雑多, macOS, Alfred, 音声入力, Apple]
categorise: 雑多
---


macOSの標準モデルだけで音声入力ができるツールを作りました。
Typelessようなツールが欲しいと思っていたんですが、外部の通信もあるので、ローカルだけで動く物が欲しいなということで、macOSの標準のモデルだけで動く事を目指しました。


<a href="https://github.com/kimitoboku/alfred-voice-input"><img src="https://opengraph.githubassets.com/1/kimitoboku/alfred-voice-input" alt="Repository" width="50%"></a>

音声入力には、Apple Speech Framework入力されたテキストの処理には、Apple Foundation modelを利用します。
Macのローカルモデルとして動作し、外部に通信することなく文字入力を行うことができます。

後処理のプロンプトは以下のように設定画面から設定することができます。

<a href="https://gyazo.com/5a9a9b334ef8ba9eee9e64746ef13e85"><img src="https://i.gyazo.com/5a9a9b334ef8ba9eee9e64746ef13e85.png" alt="後処理のプロンプト" width="50%"></a>

よく使う辞書を登録する機能を追加しています。

<a href="https://gyazo.com/593a69f7a7263e4b2c5d4d52890c4a36"><img src="https://i.gyazo.com/593a69f7a7263e4b2c5d4d52890c4a36.png" alt="単語の辞書" width="50%"></a>


また、ショートカットの設定はAlfredを利用しているので、好きなキーボードのショートカットなどを設定することができます。

<a href="https://gyazo.com/5a4acd6ca8b425badf057d5ad718f057"><img src="https://i.gyazo.com/5a4acd6ca8b425badf057d5ad718f057.png" alt="Image from Gyazo" width="50%"></a>

とりあえずこの記事はこのインプットメソッドで入力しています。
普段の文字での書き方と温度感が全然違うので、音声入力を自分の口調に変換するようなpromptが必要かもしれないですね。

正直、whisperのLargeとかに比べるとまだまだですし、修正もOpenAIのModelとかに比べると少し足りない部分も多いですけど、とりあえずローカルで標準のモデルだけで動く。そして軽量ということを踏まえると、まあそれなりに利用価値はあるんじゃないかなっていう気がしています。