// SPDX-License-Identifier: GPL-2.0
/*
 * Build alongside conf, using the kernel's own parser and dependency solver.
 * Read the unexpanded defconfig so defaults still follow their dependencies.
 * Only final configurations get Nixpkgs policy, never Kbuild's board probes.
 */
#include <err.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include "lkc.h"
#include "list.h"
#if __has_include(<xalloc.h>)
#include <xalloc.h>
#endif

#ifndef SYMBOL_TRANS
#define SYMBOL_TRANS 0
#endif

extern int kconfig_main(int argc, char **argv);
/* KCONFIG_WERROR was backported to some stable kernels. */
extern bool conf_errors(void) __attribute__((weak));

struct setting {
	struct list_head link;
	const char *name, *value;
	struct symbol *sym;
	bool optional, invalid;
	struct menu *choice;
};

struct candidate {
	struct list_head link;
	struct symbol *sym;
	bool selected;
};

static LIST_HEAD(settings);
static LIST_HEAD(candidates);
static size_t nr_requests;
static bool prefer_builtin;

static bool enabled(const char *name)
{
	const char *s = getenv(name);
	return s && !strcmp(s, "1");
}

/* The interactive setters check visibility immediately. Install user values
 * before resolving anything, just as conf_read_simple does for the seed. */
static bool override(struct symbol *s, const char *value)
{
	struct symbol_value *user = &s->def[S_DEF_USER];

	if (s->type == S_BOOLEAN || s->type == S_TRISTATE) {
		if (!strcmp(value, "y"))
			user->tri = yes;
		else if (!strcmp(value, "m") && s->type == S_TRISTATE)
			user->tri = mod;
		else if (!strcmp(value, "n"))
			user->tri = no;
		else
			return false;
	} else {
		if (!sym_string_valid(s, value))
			return false;
		free(user->val);
		if (s->type == S_HEX && strncasecmp(value, "0x", 2)) {
			size_t len = strlen(value) + 3;
			user->val = xmalloc(len);
			snprintf(user->val, len, "0x%s", value);
		} else {
			user->val = xstrdup(value);
		}
	}
	s->flags |= SYMBOL_DEF_USER;
	return true;
}

/* Split only the first tab. All other whitespace, quotes and # are data. */
static void read_settings(const char *path)
{
	FILE *in = fopen(path, "r");
	char *line = NULL;
	size_t size = 0;

	if (!in)
		err(1, "%s", path);
	while (getline(&line, &size, in) >= 0) {
		struct setting *r = xcalloc(1, sizeof(*r));
		char *value = strchr(line, '\t');

		r->optional = line[0] == '?';
		r->name = line + r->optional;
		if (!value || value <= r->name)
			errx(1, "invalid setting in %s", path);
		*value++ = '\0';
		value[strcspn(value, "\n")] = '\0';
		r->value = value;
		struct symbol *s = sym_find(r->name);
		if (s && s->type != S_UNKNOWN && !(s->flags & SYMBOL_CONST)) {
			r->sym = s;
			r->invalid = !override(s, value);
			s->def[S_DEF_DEF3].val = r; /* Reserved for frontends. */
		}
		list_add_tail(&r->link, &settings);
		nr_requests++;
		line = NULL; /* The setting owns this line. */
		size = 0;
	}
	if (ferror(in))
		err(1, "%s", path);
	free(line);
	fclose(in);
}

/* Replace only defconfig requests for drivers. If MODULES is off, tristates
 * behave like booleans and their defconfig values must stay intact. */
static void collect(struct menu *parent, bool auto_modules)
{
	struct symbol *requested = NULL;

	for (struct menu *m = parent->list; m; m = m->next) {
		struct symbol *s = m->sym;
		if (m->list)
			collect(m, auto_modules);
		if (!s)
			continue;

		struct setting *r = s->def[S_DEF_DEF3].val;
		if (r && parent->sym && sym_is_choice(parent->sym)) {
			if (!strcmp(r->value, "y")) {
				if (requested)
					errx(1, "conflicting choice: %s and %s", requested->name, s->name);
				requested = s;
				r->choice = parent;
			}
#ifdef SYMBOL_CHOICE
			/* Older Kconfig also stores the selected member on its parent. */
			if (!strcmp(r->value, "n") && parent->sym->def[S_DEF_USER].val == s)
				parent->sym->def[S_DEF_USER].val = NULL;
#endif
		}

		if (!auto_modules || s->type != S_TRISTATE || (s->flags & SYMBOL_TRANS) ||
		    sym_is_choice(s) || sym_is_choice_value(s) || r || (s->flags & SYMBOL_DEF3) ||
		    (prefer_builtin && s->def[S_DEF_USER].tri == yes))
			continue;
		s->flags |= SYMBOL_DEF3; /* Symbols may appear in several menus. */
		s->flags &= ~SYMBOL_DEF_USER;
		s->def[S_DEF_USER].tri = no;
		struct candidate *c = xcalloc(1, sizeof(*c));
		c->sym = s;
		list_add_tail(&c->link, &candidates);
		nr_requests++;
	}
}

/* Keep the defconfig choice when the requested replacement is invisible. */
static bool choose_members(void)
{
	struct setting *r;
	bool changed = false;

	list_for_each_entry(r, &settings, link) {
		struct symbol *s = r->sym;
		if (!r->choice)
			continue;
		sym_calc_value(s);
		if (sym_get_tristate_value(s) == yes || !sym_tristate_within_range(s, yes))
			continue;
#ifdef SYMBOL_CHOICE
		changed |= sym_set_tristate_value(s, yes);
#else
		choice_set_value(r->choice, s);
		changed = true;
#endif
	}
	return changed;
}

/* Resolve a whole batch against the same snapshot. A newly enabled driver
 * may expose more drivers or change a dependent default to built-in.
 * Only reconsider our own requests, never explicit or migrated settings. */
static bool choose_modules(void)
{
	struct candidate *c;
	bool changed = false;

	list_for_each_entry(c, &candidates, link)
		sym_calc_value(c->sym);
	list_for_each_entry(c, &candidates, link) {
		struct symbol *s = c->sym;
		if (sym_has_value(s) && !c->selected)
			continue;
		bool want = sym_tristate_within_range(s, mod) &&
			    !(prefer_builtin && !strcmp(sym_get_string_default(s), "y"));
		if (want == c->selected)
			continue;
		c->selected = want;
		if (want) {
			s->def[S_DEF_USER].tri = mod;
			s->flags |= SYMBOL_DEF_USER;
		} else {
			s->flags &= ~SYMBOL_DEF_USER;
			s->def[S_DEF_USER].tri = no;
		}
		changed = true;
	}
	if (changed)
		sym_clear_all_valid();
	return changed;
}

/* Report every mismatch, including those allowed as warnings. */
static bool check(const struct setting *r, bool ignore)
{
	struct symbol *s = r->sym;
	bool warning = ignore || r->optional;
	const char *level = warning ? "warning" : "error";
	const char *actual;

	if (!s) {
		fprintf(stderr, "%s: unused option: %s (unknown symbol, wanted '%s')\n",
			level, r->name, r->value);
		return warning;
	}
	if (r->invalid) {
		fprintf(stderr, "%s: invalid %s for %s: '%s'\n", level,
			sym_type_name(s->type), r->name, r->value);
		return warning;
	}
	/* Only the replacement for a transitional symbol is written. */
	if (s->flags & SYMBOL_TRANS)
		return true;
	sym_calc_value(s);
	if (!(s->flags & SYMBOL_WRITE)) {
		if ((s->type == S_TRISTATE || s->type == S_BOOLEAN) && !strcmp(r->value, "n"))
			return true;
		fprintf(stderr, "%s: unused option: %s (unmet dependencies, wanted '%s')\n",
			level, r->name, r->value);
		return warning;
	}
	actual = sym_get_string_value(s);
	if (!strcmp(actual, r->value) ||
	    (s->type == S_HEX && !strncmp(actual, "0x", 2) && !strcmp(actual + 2, r->value)))
		return true;
	fprintf(stderr, "%s: option not set correctly: %s (wanted '%s', got '%s')\n",
		level, r->name, r->value, actual);
	return warning;
}

int main(int argc, char **argv)
{
	const char *settings_path = getenv("NIXPKGS_SETTINGS");
	int i = argc > 1 && !strcmp(argv[1], "-s") ? 2 : 1;
	const char *seed;
	struct setting *r;
	bool ignore, failed = false;
	size_t passes = 0;

	if (!settings_path || argc != i + 2 || strcmp(conf_get_configname(), ".config"))
		return kconfig_main(argc, argv);
	if (!strncmp(argv[i], "--defconfig=", 12))
		seed = argv[i] + 12;
	else if (!strcmp(argv[i], "--olddefconfig"))
		seed = ".config";
	else
		return kconfig_main(argc, argv);

	conf_parse(argv[i + 1]);
	if (conf_read_simple(seed, S_DEF_USER) || (conf_errors && conf_errors()))
		errx(1, "could not read %s", seed);
	read_settings(settings_path);
	sym_calc_value(modules_sym);
	prefer_builtin = enabled("PREFER_BUILTIN");
	collect(&rootmenu, enabled("AUTO_MODULES") && sym_get_tristate_value(modules_sym) == yes);
	sym_clear_all_valid();

	/* Settle automatic modules before choosing newly visible members. */
	while (choose_modules() || choose_members()) {
		if (++passes > nr_requests + 1)
			errx(1, "kernel configuration did not converge");
	}

	ignore = enabled("ignoreConfigErrors");
	list_for_each_entry(r, &settings, link)
		failed |= !check(r, ignore);
	if (failed || conf_write(NULL))
		return 1;
	FILE *done = fopen(".nixpkgs-configured", "w");
	if (!done || fclose(done))
		err(1, ".nixpkgs-configured");
	return 0;
}
