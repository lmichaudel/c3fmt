module switch_align;

macro void f($test, test)
{
	switch (test)
	{
		case A:           foo(1);
		case B_T:         foo(2);
		case LONGER_NAME: foo(3);
		default:          foo(4);
	}
	$switch $test:
		$case A:   foo(1);
		$case B_T: foo(2);
		$default:  foo(4);
	$endswitch
}

fn void g(int t)
{
	switch (t)
	{
		case 1:   foo(1); // one
		case 22:  foo(2); // two
		case 333: foo(3);
		case 4:
		case 55555: foo(5);
		case 6:     bar(6);
		case 7:
			foo(7);
			bar(7);
		case 888: foo(8);

		case 9: foo(9);
		// standalone
		case 1000: foo(10);
		case 11:   foo(11);
		default:   foo(0);
	}
}

macro void h($t)
{
	$switch $t:
		$case 1: // c
			foo(1);
		$case 2:
		$case 3:
			foo(2);
			bar();
		$default: foo(3); // trailing
	$endswitch
}

macro void long_label($t)
{
	$switch:
		$case env::X86_64: return 318;
		$case env::ARCH_TYPE == ARM || env::ARCH_TYPE == ARMB: return 384;
		$case env::X86: return 355;
	$endswitch
}