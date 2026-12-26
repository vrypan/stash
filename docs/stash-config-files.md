# Stash config files before editing them

Use `stash` to snapshot config files before editing them instead of creating `.bak` files:

```bash
stash push nginx.conf
```

This saves the file's contents and records `filename=nginx.conf`. Run it again
as you make changes to build a lightweight history without cluttering your
working directory:

```bash
$ stash ls --size --date --name
myzkd7n0  3.3K  Apr  8 09:32  nginx.conf
fw72rf7v  3.4K  Apr  8 09:31  nginx.conf
rfpx2e48  3.4K  Apr  8 09:30  nginx.conf
```

## Compare snapshots

Compare the latest snapshot with the current file:

```bash
$ diff -u <(stash cat @1) nginx.conf
--- /dev/fd/11  2026-04-08 12:35:49
+++ nginx.conf  2026-04-08 12:33:49
@@ -59,8 +59,8 @@


     server {
-        listen        one.example.com;
-        server_name   one.example.com  www.one.example.com;
+        listen        example.com;
+        server_name   example.com  www.example.com;

         access_log   /var/log/nginx.access_log  main;
```

Compare an earlier snapshot with the current file:

```bash
diff -u <(stash cat @2) nginx.conf
```

Compare two snapshots directly:

```bash
diff -u <(stash cat @2) <(stash cat @1)
```

## Tag a known-good version

```bash
$ stash attr @2 status=good

$ stash ls --size --date --attrs=list
myzkd7n0  3.3K  Apr  8 09:32  nginx.conf
fw72rf7v  3.4K  Apr  8 09:31  nginx.conf  good
rfpx2e48  3.4K  Apr  8 09:30  nginx.conf
```

## Restore a snapshot

```bash
stash cat @1 > nginx.conf
```

## Delete old snapshots

Use `stash rm <ref>` to remove a single entry, or `--before` to remove all
entries older than a given one:

```bash
$ stash rm --before myzkd7n0
Remove 2 entries older than myzkd7n0? [y/N] y

$ stash ls --size --date --name
myzkd7n0  3.3K  Apr  8 09:32  nginx.conf
```
