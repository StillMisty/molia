#include "my_application.h"

#if defined(__GLIBC__)
#include <malloc.h>
#endif

int main(int argc, char** argv) {
#if defined(__GLIBC__)
  // 限制 glibc 按线程分配的 arena 数量。Flutter 引擎 / GTK / mpv / FFmpeg
  // 会拉起不少线程，默认每个线程可能落到独立 arena（上限 8 × CPU 核数）；
  // 释放的页分散留在各自 arena 里，托盘 trim 也只能逐页归还。启动时在任何
  // 线程 / 音频引擎创建前收口到 2 个 arena，配合平台 malloc_trim 降低托盘态
  // 的常驻与碎片（见 docs/memory.md §12）。
  mallopt(M_ARENA_MAX, 2);
#endif
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
