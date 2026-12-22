// SPDX-License-Identifier: GPL-2.0
/*
 * Nixpkgs frontend for the kernel's own Kconfig implementation.
 * Kbuild supplies the architecture, compiler probes and defconfig path.
 * Keep intermediate and special targets on the upstream entry point.
 */
#include <err.h>
#include <string.h>
#include "lkc.h"

extern int kconfig_main(int argc, char **argv);

struct setting {
	char *name, *value;
	struct symbol *sym;
	bool optional;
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

static bool driver(struct symbol *sym)
{
	return sym && sym->type == S_TRISTATE && !transitional(sym) && !sym_is_choice(sym) &&
	       !sym_is_choice_value(sym);
}

static struct setting *lookup(const char *name)
{
	for (size_t i = 0; i < nr_settings; i++)
		if (!strcmp(settings[i].name, name))
			return &settings[i];
	return NULL;
}

/* Nix sorts settings by name. Split only the first tab so strings keep
 * whitespace, quotes, backslashes, and literal comment characters. */
static void read_settings(const char *path)
{
	FILE *in = fopen(path, "r");
	char *line = NULL;
	size_t size = 0;
	if (!in)
		err(1, "%s", path);
	while (getline(&line, &size, in) >= 0) {
		char *value = strchr(line, '\t');
		bool optional = line[0] == '?';
		char *name = line + optional;
		if (!value || value <= name)
			errx(1, "invalid setting in %s", path);
		*value++ = '\0';
		value[strcspn(value, "\n")] = '\0';
		struct symbol *sym = sym_find(name);
		if (sym && (sym->type == S_UNKNOWN || (sym->flags & SYMBOL_CONST)))
			sym = NULL;
		settings = realloc(settings, (nr_settings + 1) * sizeof(*settings));
		if (!settings)
			err(1, "settings");
		settings[nr_settings++] = (struct setting){name, value, sym, optional};
		/* Keep the line alive as storage for the setting. */
		line = NULL;
		size = 0;
	}
	if (ferror(in))
		err(1, "%s", path);
	free(line);
	fclose(in);
}

static void write_setting(FILE *out, const struct setting *s)
{
	const char *v = s->value;

	if (!s->sym)
		return; /* Report unknown names together during validation. */
#ifdef SYMBOL_CHOICE
	/* Before 6.11, reading two enabled members loses the seed choice.
	 * Apply the requested member once we know it is visible. */
	if (sym_is_choice_value(s->sym) && !strcmp(v, "y"))
		return;
#endif
	fprintf(out, "CONFIG_%s=", s->name);
	if (s->sym->type == S_STRING) {
		fputc('"', out);
		for (; *v; v++) {
			if (*v == '"' || *v == '\\')
				fputc('\\', out);
			fputc(*v, out);
		}
		fputc('"', out);
	} else {
		if (s->sym->type == S_HEX && *v && !v[strspn(v, "0123456789ABCDEFabcdef")])
			fputs("0x", out);
		fputs(v, out);
	}
	fputc('\n', out);
}

static void merge_seed(const char *path)
{
	FILE *in = fopen(path, "r");
	char *line = NULL;
	size_t size = 0;
	struct setting *m = lookup("MODULES");
	bool modules = false;

	if (!in && getenv("srctree") && *path != '/') {
		char *full = malloc(strlen(getenv("srctree")) + strlen(path) + 2);
		if (!full)
			err(1, "defconfig path");
		sprintf(full, "%s/%s", getenv("srctree"), path);
		in = fopen(full, "r");
		free(full);
	}
	if (!in)
		err(1, "%s", path);

	/* Without modules, tristates act as booleans. Keep their seed values. */
	if (m)
		modules = !strcmp(m->value, "y");
	else {
		while (getline(&line, &size, in) >= 0)
			if (!strcmp(line, "CONFIG_MODULES=y\n") ||
			    !strcmp(line, "CONFIG_MODULES=y"))
				modules = true;
		if (ferror(in) || fseek(in, 0, SEEK_SET))
			err(1, "%s", path);
	}

	FILE *out = fopen(".nixpkgs-config", "w");
	if (!out)
		err(1, ".nixpkgs-config");
	while (getline(&line, &size, in) >= 0) {
		char *key = NULL;
		if (!strncmp(line, "CONFIG_", 7))
			key = line + 7;
		else if (!strncmp(line, "# CONFIG_", 9))
			key = line + 9;
		if (key) {
			char *end = key + strcspn(key, "= \n");
			char sep = *end;
			*end = '\0';
			struct symbol *sym = sym_find(key);
			bool overridden = lookup(key) != NULL;
			*end = sep;
			if (overridden || (auto_modules && modules && driver(sym) &&
					   !(prefer_builtin && !strncmp(end, "=y", 2))))
				continue;
		}
		fputs(line, out);
	}
	if (ferror(in))
		err(1, "%s", path);
	free(line);
	fclose(in);
	fputc('\n', out);
	for (size_t i = 0; i < nr_settings; i++)
		write_setting(out, &settings[i]);
	if (ferror(out) || fclose(out))
		err(1, ".nixpkgs-config");
}

static bool choices(struct menu *parent, bool apply)
{
	struct symbol *group = parent->sym;
	struct symbol *requested = NULL;
	bool changed = false;

	for (struct menu *m = parent->list; m; m = m->next) {
		struct symbol *s = m->sym;
		if (m->list)
			changed |= choices(m, apply);
		if (!group || !sym_is_choice(group) || !s || !s->name)
			continue;
		struct setting *r = lookup(s->name);
		if (r && !strcmp(r->value, "y")) {
			if (requested)
				errx(1, "conflicting choice: %s and %s", requested->name, s->name);
			requested = s;
		}
	}
	if (apply && requested) {
		sym_calc_value(requested);
		if (sym_get_tristate_value(requested) != yes &&
		    sym_tristate_within_range(requested, yes))
			changed |= sym_set_tristate_value(requested, yes);
	}
	return changed;
}

struct candidate {
	struct symbol *sym;
	bool selected;
};

static struct candidate *candidates;
static size_t count;

static void collect(struct menu *parent)
{
	for (struct menu *m = parent->list; m; m = m->next) {
		struct symbol *s = m->sym;
		if (driver(s) && !sym_has_value(s) && !lookup(s->name)) {
			if (count % 256 == 0) {
				candidates =
				    realloc(candidates, (count + 256) * sizeof(*candidates));
				if (!candidates)
					err(1, "module candidates");
			}
			candidates[count++] = (struct candidate){s, false};
		}
		if (m->list)
			collect(m);
	}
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

	for (size_t i = 0; i < nr_settings; i++) {
		struct setting *r = &settings[i];
		struct symbol *s = r->sym;
		const char *actual = NULL;
		bool warning = r->optional || enabled("ignoreConfigErrors");
		const char *level = warning ? "warning" : "error";
		if (s) {
			sym_calc_value(s);
			if (transitional(s)) {
				/* Kconfig writes only the replacement, which can also
				 * have its own explicit override. Its parser accepts
				 * the first letter of a tristate, so check the rest. */
				if (sym_has_value(s) &&
				    ((s->type != S_BOOLEAN && s->type != S_TRISTATE) ||
				     (strlen(r->value) == 1 && strchr("ymn", r->value[0]))))
					continue;
				fprintf(stderr, "%s: invalid %s for transitional option %s: '%s'\n",
					level, sym_type_name(s->type), r->name, r->value);
				failed |= !warning;
				continue;
			}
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
		if (actual)
			fprintf(stderr,
				"%s: option not set correctly: %s (wanted '%s', got '%s')\n", level,
				r->name, r->value, actual);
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

	auto_modules = enabled("AUTO_MODULES");
	prefer_builtin = enabled("PREFER_BUILTIN");
	conf_parse(argv[i + 1]);
	read_settings(settings_path);
	choices(&rootmenu, false);
	merge_seed(seed);
	if (conf_read(".nixpkgs-config") || conf_errors())
		return 1;
	if (auto_modules)
		collect(&rootmenu);
	for (size_t pass = 0;; pass++) {
		if (pass > count + nr_settings + 1)
			errx(1, "kernel configuration did not converge");
		if (choose_modules()) {
			sym_clear_all_valid();
			continue;
		}
#ifdef SYMBOL_CHOICE
		if (choices(&rootmenu, true))
			continue;
#endif
		break;
	}
	return check() || conf_write(NULL);
}
