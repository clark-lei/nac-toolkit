# CarLife 原生宽屏辅助库

此库通过 CarLife 服务的 encodeCmdFeatureConfig 接口追加 DISABLE_RESOLUTION_OPTION=1。NAC ARM32 的每条能力包含一个四字节的字符串对象指针和一个四字节的整数。辅助库保留原条目，只为新增条目构造和销毁字符串。固件配方校验车机 CarLife 服务库的 SHA-256。

使用 Zig 0.14.1 在仓库根目录编译。

    zig cc -target arm-linux-gnueabihf.2.17 -mcpu=cortex_a9 -shared -fPIC -O2 -Wall -Wextra -Werror components/carlife_fullscreen/src/wide-feature.c -ldl -o components/carlife_fullscreen/helpers/libnac-carlife-wide.so

重编译后，同步更新两个 CarLife 固件配方中的辅助库 SHA-256。
