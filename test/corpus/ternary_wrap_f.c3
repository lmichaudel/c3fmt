module demo;

fn void f()
{
	double result    = (long_condition_declaration_a && long_condition_declaration_b)
		? (awesome_numerator / awesome_denominator)
		: (other_numerator / other_denominator);
	double result2   = long_condition_declaration
		? (awesome_numerator / awesome_denominator)
		: (other_numerator / other_denominator_long_name);
	double short_one = cond ? a : b;
}

fn double g()
{
	double r = (very_long_condition_declaration_alpha && very_long_condition_declaration_beta
		&& very_long_condition_gamma)
		? numerator_value
		: other_value;
	foo(
		first_argument_value,
		(long_condition_declaration_a && long_condition_declaration_b) ? awesome_value : other_value_name
	);
	return long_condition_declaration_a && long_condition_declaration_b ? (awesome_numerator / awesome_denominator) : 0;
	int x = a ? b : c;
}