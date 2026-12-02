# USB receipt performance pass
- Draft printing retains pending payment/order checks but skips redundant online ping; the authenticated draft API itself is required to succeed. Payment checks still ping.
- Draft and final receipt printing no longer enumerate printers in a separate PowerShell process. The RAW worker still checks the queue is USB before writing.
- Online final receipt uses the already loaded configuration for rendering and dispatch.
- USB_PRINT PERF records elapsed milliseconds per stage, Edge substage and total for online/draft jobs.
- Fresh ERPNext HTML is fetched for each online receipt; no stale receipt cache. No changes to cutter, format, receipt guard or offline settlement.
- Edge and PowerShell remain per-job processes for isolation and known working file transport. Measure before introducing persistent workers.
- Windows build and physical printing not executed here. Compare first and subsequent draft/receipt prints; test unplugged printer and payment checks.
