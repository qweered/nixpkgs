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

extern int kconfig_main(int argc, char **argv);
/* KCONFIG_WERROR was backported to some stable kernels. */
extern bool conf_errors(void) __attribute__((weak));

struct setting {
	const char *name, *value;
	struct symbol *sym;
	bool optional, invalid;
	struct menu *choice;
};

static struct setting *settings;
static size_t nr_settings;
static bool auto_modules, prefer_builtin;

static bool enabled(const char *name)
{
	const char *s = getenv(name);
	return s && !strcmp(s, "1");
}

static bool transitional(struct symbol *sym)
{
#ifdef SYMBOL_TRANS
	return sym->flags & SYMBOL_TRANS;
#else
	return false;
#endif
}

/* The interactive setters check visibility immediately. Install user values
 * before resolving anything, just as conf_read_simple does for the seed. */
static bool override(struct symbol *s, const char *value)
{
	struct symbol_value *user = &s->def[S_DEF_USER];

	switch (s->type) {
	case S_BOOLEAN:
	case S_TRISTATE:
		if (!strcmp(value, "y"))
			user->tri = yes;
		else if (!strcmp(value, "m") && s->type == S_TRISTATE)
			user->tri = mod;
		else if (!strcmp(value, "n"))
			user->tri = no;
		else
			return false;
		break;
	case S_INT:
	case S_HEX:
	case S_STRING:
		if (!sym_string_valid(s, value))
			return false;
		free(user->val);
		if (s->type == S_HEX && strncasecmp(value, "0x", 2)) {
			size_t len = strlen(value) + 3;
			user->val = malloc(len);
			if (!user->val)
				err(1, "hex value");
			snprintf(user->val, len, "0x%s", value);
		} else if (!(user->val = strdup(value)))
			err(1, "strdup");
		break;
	default:
		return false;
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
		bool optional = line[0] == '?';
		char *name = line + optional;
		char *value = strchr(name, '\t');
		struct symbol *sym;

		if (!value || value == name)
			errx(1, "invalid setting in %s", path);
		*value++ = '\0';
		value[strcspn(value, "\n")] = '\0';
		sym = sym_find(name);
		if (sym && (sym->type == S_UNKNOWN || (sym->flags & SYMBOL_CONST)))
			sym = NULL;
		if (nr_settings % 128 == 0) {
			settings = realloc(settings, (nr_settings + 128) * sizeof(*settings));
			if (!settings)
				err(1, "settings");
		}
		settings[nr_settings++] = (struct setting){
			name, value, sym, optional, false, NULL
		};
		/* Keep the line alive as storage for the setting. */
		line = NULL;
		size = 0;
	}
	if (ferror(in))
		err(1, "%s", path);
	free(line);
	fclose(in);

	/* S_DEF_DEF3 is reserved by Kconfig for frontend use. Attach the
	 * requests only once their array has stopped moving. */
	for (size_t i = 0; i < nr_settings; i++) {
		struct setting *r = &settings[i];
		if (r->sym) {
			r->sym->def[S_DEF_DEF3].val = r;
			r->invalid = !override(r->sym, r->value);
		}
	}
}

struct candidate {
	struct symbol *sym;
	bool selected;
};

static struct candidate *candidates;
static size_t count;

/* Replace only defconfig requests for drivers. If MODULES is off, tristates
 * behave like booleans and their defconfig values must stay intact. */
static void collect(struct menu *parent)
{
	struct symbol *requested = NULL;

	for (struct menu *m = parent->list; m; m = m->next) {
		struct symbol *s = m->sym;
		if (m->list)
			collect(m);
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

		if (!auto_modules || s->type != S_TRISTATE || transitional(s) ||
		    sym_is_choice(s) || sym_is_choice_value(s) || r || (s->flags & SYMBOL_DEF3) ||
		    (prefer_builtin && s->def[S_DEF_USER].tri == yes))
			continue;
		s->flags |= SYMBOL_DEF3; /* Symbols may appear in several menus. */
		s->flags &= ~SYMBOL_DEF_USER;
		s->def[S_DEF_USER].tri = no;
		if (count % 256 == 0) {
			candidates = realloc(candidates, (count + 256) * sizeof(*candidates));
			if (!candidates)
				err(1, "module candidates");
		}
		candidates[count++] = (struct candidate){s, false};
	}
}

/* Keep the defconfig choice when the requested replacement is invisible. */
static bool choose_members(void)
{
	bool changed = false;

	for (size_t i = 0; i < nr_settings; i++) {
		struct setting *r = &settings[i];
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
	bool changed = false;

	for (size_t i = 0; i < count; i++)
		sym_calc_value(candidates[i].sym);
	for (size_t i = 0; i < count; i++) {
		struct candidate *c = &candidates[i];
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
	return changed;
}

static int check(void)
{
	bool failed = false;
	bool ignore = enabled("ignoreConfigErrors");

	for (size_t i = 0; i < nr_settings; i++) {
		struct setting *r = &settings[i];
		struct symbol *s = r->sym;
		bool warning = r->optional || ignore;
		const char *level = warning ? "warning" : "error";
		const char *actual = NULL;

		if (s && !r->invalid) {
			/* Only the replacement for a transitional symbol is written. */
			if (transitional(s))
				continue;
			sym_calc_value(s);
			if (s->flags & SYMBOL_WRITE)
				actual = sym_get_string_value(s);
			if (!actual && (s->type == S_TRISTATE || s->type == S_BOOLEAN) &&
			    !strcmp(r->value, "n"))
				continue;
			if (actual && !strcmp(actual, r->value))
				continue;
			if (actual && s->type == S_HEX && !strncmp(actual, "0x", 2) &&
			    !strcmp(actual + 2, r->value))
				continue;
		}
		if (r->invalid)
			fprintf(stderr, "%s: invalid %s for %s: '%s'\n", level,
				sym_type_name(s->type), r->name, r->value);
		else if (actual)
			fprintf(stderr, "%s: option not set correctly: %s (wanted '%s', got '%s')\n",
				level, r->name, r->value, actual);
		else
			fprintf(stderr, "%s: unused option: %s (%s, wanted '%s')\n", level, r->name,
				s ? "unmet dependencies" : "unknown symbol", r->value);
		failed |= !warning;
	}
	return failed;
}

int main(int argc, char **argv)
{
	const char *settings_path = getenv("NIXPKGS_SETTINGS");
	int i = argc > 1 && !strcmp(argv[1], "-s") ? 2 : 1;
	const char *seed;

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
	auto_modules = enabled("AUTO_MODULES") && sym_get_tristate_value(modules_sym) == yes;
	prefer_builtin = enabled("PREFER_BUILTIN");
	collect(&rootmenu);
	sym_clear_all_valid();

	for (size_t pass = 0;; pass++) {
		if (pass > count + nr_settings + 1)
			errx(1, "kernel configuration did not converge");
		if (choose_modules()) {
			sym_clear_all_valid();
			continue;
		}
		if (!choose_members())
			break;
	}
	if (check() || conf_write(NULL))
		return 1;
	FILE *done = fopen(".nixpkgs-configured", "w");
	if (!done || fclose(done))
		err(1, ".nixpkgs-configured");
	return 0;
}
