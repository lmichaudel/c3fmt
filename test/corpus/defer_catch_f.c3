module defer_catch;

import std::io;

fn void f()
{
	defer (catch err)
	{
		io::printn("cleanup");
	}
	defer (catch err) io::printn("cleanup");
	defer catch
	{
		io::printn("x");
	}
	defer io::printn("y");
}