#include <caml/mlvalues.h>
#include <caml/memory.h>
#include <caml/alloc.h>
#include <caml/fail.h>
#include <caml/bigarray.h>
#include <sys/mman.h>
#include <unistd.h>

CAMLprim value caml_mmap_file(value v_fd, value v_size) {
    CAMLparam2(v_fd, v_size);
    CAMLlocal1(v_result);

    int fd = Int_val(v_fd);
    intnat size = Long_val(v_size);

    void *addr = mmap(NULL, size, PROT_READ, MAP_PRIVATE, fd, 0);
    if (addr == MAP_FAILED) {
        caml_failwith("mmap failed");
    }

    /* Advise kernel about sequential access pattern */
    madvise(addr, size, MADV_SEQUENTIAL);

    /* Create a bigarray that wraps the mmap'd memory */
    v_result = caml_ba_alloc_dims(
        CAML_BA_UINT8 | CAML_BA_C_LAYOUT | CAML_BA_EXTERNAL,
        1,
        addr,
        size
    );

    CAMLreturn(v_result);
}

CAMLprim value caml_munmap_file(value v_arr) {
    CAMLparam1(v_arr);

    struct caml_ba_array *ba = Caml_ba_array_val(v_arr);
    void *addr = ba->data;
    intnat size = ba->dim[0];

    munmap(addr, size);

    CAMLreturn(Val_unit);
}
