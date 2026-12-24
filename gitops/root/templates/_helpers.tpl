{{- define "root.syncPolicy" -}}
automated:
  prune: true
  selfHeal: true
# Without refresh, a failed sync keeps retrying the commit it started with and
# never sees the fix that was pushed after it.
retry:
  refresh: true
  limit: 10
  backoff: {duration: 10s, factor: 2, maxDuration: 2m}
{{- end -}}
