plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.miumusic.miu_music"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.miumusic.miu_music"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        // 34 会让 Android 15 不再强制 edge-to-edge，页面顶部出现「状态栏没铺满」的色带；
        // 恢复 35（强制沉浸式），机型兼容靠「非混淆 + 主题背景同色 + 原生显式 edge-to-edge」保证。
        targetSdk = 35
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        // 对外展示版本跟随 pubspec（1.49.1）：手机版原包展示真实版本号，
        // 停用/更新检查走 versionCode（2491），与服务端停用线保持一致。
        versionName = flutter.versionName

        // 精简包：加 -PslimAbi=true 构建时只打进 arm64-v8a 的原生库。
        // 第三方 AAR（汽水指纹 SDK / quickjs / dartjni 等）默认会把 x86_64、
        // armeabi-v7a 的 .so 一起塞进包，手机端用不到，白占 10MB+。
        if (project.hasProperty("slimAbi")) {
            ndk {
                abiFilters.clear()
                abiFilters.add("arm64-v8a")
            }
        }

        // 只保留中文 / 英文资源：库里的几十种语言字符串白占几百 KB。
        resourceConfigurations.addAll(listOf("zh", "zh-rCN", "zh-rTW", "en"))
    }

    signingConfigs {
        // 固定签名文件，保证每个版本的证书指纹一致：
        // Android 只有同签名才能覆盖安装，否则必须卸载 -> 本地数据会被清除。
        create("stable") {
            storeFile = file("miu-debug.keystore")
            storePassword = "android"
            keyAlias = "androiddebugkey"
            keyPassword = "android"
        }
    }

    // AGP 9 默认关闭自定义 resValue，应用名按 flavor 区分需要显式打开
    buildFeatures {
        resValues = true
    }

    // 一套内核，四个安卓分支：
    //   phone 手机版（沿用原包名，老用户可直接覆盖升级）
    //   pad   平板版 / tv 电视版 / car 车机版（独立包名，可与手机版共存）
    // 差异点只有：应用名、图标入口（TV leanback）、屏幕方向、Dart 侧形态参数。
    flavorDimensions += "form"
    productFlavors {
        create("phone") {
            dimension = "form"
            // 1.52：手机版沿用原包名 com.miumusic.miu_music（老用户可直接覆盖），
            // 显示名带版本号，出包即「栖音音乐1.52」。
            resValue("string", "app_name", "栖音音乐1.52")
        }
        // 共存版：独立 applicationId，可与已装的手机版 com.miumusic.miu_music
        // 同时安装、互不覆盖。包含 1.52 全套切歌提速 + 恢复的双播放器无缝交叉淡化。
        create("coexist") {
            dimension = "form"
            applicationId = "com.miumusic.miu_music.coexist"
            resValue("string", "app_name", "栖音音乐1.52共存版")
        }
        // 汽水伪装包：包名 / 应用名与汽水音乐一致，让 vivo 原子随身听按
        // 汽水的白名单完整驱动（收藏、队列、跳播全量开放）。
        // 注意：与官方汽水签名不同，装前需卸载官方版；也不与栖音共存冲突。
        // 咪咕伪装包：包名 / 应用名与咪咕音乐一致，供 vivo 原子随身听白名单识别。
        create("migu") {
            dimension = "form"
            applicationId = "cmccwm.mobilemusic"
            // 恢复「第一个咪咕音乐包」的构建方式：应用名直接在 flavor 里
            // 声明为「咪咕音乐」，不额外放 res/values 资源文件，避免与
            // gradle resValue 生成的同名资源冲突。
            resValue("string", "app_name", "咪咕音乐")
        }
        create("qishui") {
            dimension = "form"
            applicationId = "com.luna.music"
            resValue("string", "app_name", "汽水音乐")
        }
        // vivo 伪装包：包名与 vivo 自带「i音乐 / 随身听」的本地音乐组件一致，
        // OriginOS 的原子随身听白名单（settings: musicwidget_list_pkg_type_key，
        // 默认值就是 "com.android.bbkmusic.local"）会直接把它当自家音源，
        // 于是原子岛 / 锁屏 / 通知中心的媒体卡片按系统级样式完整铺开。
        // 注意：vivo / iQOO 真机若仍装着系统的 i音乐，同包名不同签名装不上，
        // 需先卸载系统 i音乐（或停用）再安装本包。
        create("vivo") {
            dimension = "form"
            applicationId = "com.android.bbkmusic.local"
            resValue("string", "app_name", "i音乐")
        }
        create("pad") {
            dimension = "form"
            // 1.5 平板共存版：换独立后缀，与已装的 1.48.5（.pad）共存不覆盖。
            // 1.52：显示名随版本更新（本次出 phone 包，pad 保持同步便于共存）。
            applicationIdSuffix = ".pad15"
            resValue("string", "app_name", "栖音音乐1.52")
        }
        create("tv") {
            dimension = "form"
            applicationIdSuffix = ".tv"
            resValue("string", "app_name", "栖音音乐TV")
        }
        create("car") {
            dimension = "form"
            applicationIdSuffix = ".car"
            resValue("string", "app_name", "栖音音乐车机版")
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("stable")
            // R8（Java/Kotlin 层）保持关闭：个别机型（HyperOS / 鸿蒙兼容层）
            // 在 R8 包上会出现启动异常、点图标跳「应用详情」，这是已复现的
            // 兼容性回归。Flutter 业务逻辑编译进 libapp.so，R8 对它无保护
            // 作用。真正的加固交给：①构建期 Dart 混淆（--obfuscate，逆向出的
            // 符号全是 a/b/c、代码错乱不可读）；②Dart 层核心密钥/网关域名
            // 密文存储、运行时还原（secret.dart），strings 搜不到明文。
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }

    // 旧式打包：把 .so 解压到本地（而非 APK 内压缩按需映射）。
    // 部分 OEM（一加 / OPPO ColorOS）的安装器对「APK 内压缩的原生库」
    // 处理有 bug，表现为装得上但点图标跳「应用详情」、或打开即退。
    // 用传统解压方式可规避，代价是安装包略大、占用空间略多。
    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
