module string_concat_align_wrap;

fn void f(int a)
{
    foo(
        "the checkpoint at block %d is older than the one at block %d, so the newer one wins and the older one "
        "is kept only as a fallback for the next mount",
        a
    );
    a_much_longer_function_name(
        "the checkpoint at block %d is older than the one at block %d, so the newer one "
        "wins and the older one is kept only as a fallback for the next mount",
        a
    );
}

fn void g()
{
    String message = "the checkpoint at block %d is older than the one at block %d, so the newer one wins and "
                     "the older one is kept only as a fallback";
}