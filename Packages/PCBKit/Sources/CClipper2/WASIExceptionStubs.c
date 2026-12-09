// The WebAssembly C++ library is built without exceptions, so it doesn't
// define the functions a `throw` calls. Clipper2 throws only on internal
// errors; in the browser build those stop the program instead.
#if defined(__wasi__)
#include <stddef.h>

void *__cxa_allocate_exception(size_t size) {
    (void)size;
    __builtin_trap();
}

void __cxa_throw(void *exception, void *type, void (*destructor)(void *)) {
    (void)exception;
    (void)type;
    (void)destructor;
    __builtin_trap();
}
#endif
