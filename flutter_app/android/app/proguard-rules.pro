# ReaderQ Flutter 2.0 Android R8 / ProGuard 规则

# 保留源码文件名与行号表，便于 Google Play 崩溃堆栈准确还原
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile

# 保留本应用全部原生桥接、服务、桌面小组件与数据类
-keep class ai.qiuyang.readerq.** { *; }

# 保留 Flutter 引擎与插件反射入口
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.embedding.** { *; }
-keep class io.flutter.plugins.** { *; }

# 保留 JNA / FFI 原生库加载入口（如有插件依赖）
-keep class com.sun.jna.** { *; }
-dontwarn com.sun.jna.**

# Flutter 引擎内置的可选 Play Core deferred components（未使用分包动态交付）
-dontwarn com.google.android.play.core.splitcompat.**
-dontwarn com.google.android.play.core.splitinstall.**
-dontwarn com.google.android.play.core.tasks.**
