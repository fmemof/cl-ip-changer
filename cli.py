#!/usr/bin/env python3
"""Interactive terminal Cloudflare DNS updater; Python standard library only."""
import json, ipaddress, urllib.request, urllib.error, urllib.parse, sys, getpass, os

DATA = "/etc/cf-dns-manager"
API = "https://api.cloudflare.com/client/v4"
TOKEN_FILE = DATA + "/token"

class AuthenticationError(RuntimeError):
    pass

def request(method, path, token, payload=None):
    body = None if payload is None else json.dumps(payload).encode()
    req = urllib.request.Request(API + path, data=body, method=method, headers={
        "Authorization": "Bearer " + token,
        "Content-Type": "application/json",
    })
    try:
        with urllib.request.urlopen(req, timeout=20) as response:
            result = json.load(response)
    except urllib.error.HTTPError as exc:
        try:
            detail = json.loads(exc.read().decode())
            errors = detail.get("errors", [])
            message = "; ".join(x.get("message", "") for x in errors)
            if exc.code == 401 or any(x.get("code") in (10000, 9109) for x in errors):
                raise AuthenticationError(message or "Cloudflare token is invalid or expired") from exc
        except AuthenticationError:
            raise
        except Exception:
            message = str(exc)
        raise RuntimeError(message or ("HTTP " + str(exc.code)))
    if not result.get("success"):
        errors = result.get("errors", [])
        message = "; ".join(x.get("message", "Cloudflare API error") for x in errors)
        if any(x.get("code") in (10000, 9109) for x in errors):
            raise AuthenticationError(message or "Cloudflare token is invalid or expired")
        raise RuntimeError(message)
    return result.get("result")

def public_ip():
    errors = []
    for url in ("https://api.ipify.org", "https://icanhazip.com"):
        try:
            with urllib.request.urlopen(url, timeout=8) as response:
                return str(ipaddress.ip_address(response.read().decode().strip()))
        except Exception as exc:
            errors.append(str(exc))
    raise RuntimeError("تشخیص IP عمومی سرور ناموفق بود: " + " / ".join(errors))

def main():
    try:
        with open(TOKEN_FILE, encoding="utf-8") as f:
            token = f.read().strip()

        def api_request(method, path, payload=None):
            nonlocal token
            try:
                return request(method, path, token, payload)
            except AuthenticationError:
                print("\\nتوکن ذخیره‌شده Cloudflare معتبر نیست یا منقضی شده.")
                new_token = getpass.getpass("توکن جدید Cloudflare را وارد کن: ").strip()
                if not new_token:
                    raise RuntimeError("توکن جدید وارد نشد؛ هیچ تغییری انجام نشد.")
                token = new_token
                fd = os.open(TOKEN_FILE, os.O_WRONLY | os.O_TRUNC)
                try:
                    os.write(fd, (token + "\\n").encode())
                finally:
                    os.close(fd)
                os.chmod(TOKEN_FILE, 0o600)
                print("توکن جدید ذخیره شد؛ در حال بررسی مجدد...")
                return request(method, path, token, payload)
        with open(DATA + "/config.json", encoding="utf-8") as f:
            config = json.load(f)
        records = config["records"]
        if len(records) != 3:
            raise RuntimeError("تنظیمات باید دقیقاً شامل سه رکورد باشد.")

        server_ip = public_ip()
        print("\nمدیریت DNS کلادفلر")
        print("=" * 56)
        print("IP عمومی این سرور:", server_ip)

        current_records = []
        print("\nوضعیت فعلی رکوردها:")
        for record in records:
            current = api_request("GET", "/zones/{}/dns_records/{}".format(
                record["zone_id"], record["record_id"]), token)
            current_records.append((record, current))
            proxy = "Proxy روشن" if record.get("proxied") else "DNS Only"
            print("  {:30} {:16} [{}]".format(
                record["name"], current.get("content", "?"), proxy))

        answer = input("\nهر سه رکورد به IP همین سرور تغییر کنند؟ [y/N]: ").strip().lower()
        if answer in ("y", "yes", "بله"):
            target_ip = server_ip
        else:
            entered = input("IP جدید موردنظر را وارد کن (برای لغو، خالی بگذار): ").strip()
            if not entered:
                print("لغو شد؛ هیچ تغییری در DNS انجام نشد.")
                return 0
            try:
                target_ip = str(ipaddress.ip_address(entered))
            except ValueError:
                print("IP واردشده معتبر نیست؛ هیچ تغییری انجام نشد.")
                return 1
            print("\nIP انتخاب‌شده برای هر سه رکورد:", target_ip)
            confirm = input("با این IP هر سه رکورد به‌روزرسانی شوند؟ [y/N]: ").strip().lower()
            if confirm not in ("y", "yes", "بله"):
                print("لغو شد؛ هیچ تغییری در DNS انجام نشد.")
                return 0

        print("\nدر حال به‌روزرسانی رکوردها به", target_ip)
        failed = 0
        for record, current in current_records:
            payload = {
                "type": current["type"],
                "name": current["name"],
                "content": target_ip,
                "ttl": current.get("ttl", 1),
                "proxied": bool(record.get("proxied")),
            }
            if "comment" in current:
                payload["comment"] = current["comment"]
            if "tags" in current:
                payload["tags"] = current["tags"]
            try:
                api_request("PUT", "/zones/{}/dns_records/{}".format(
                    record["zone_id"], record["record_id"]), token, payload)
                print("  [موفق]  {} -> {}".format(record["name"], target_ip))
            except Exception as exc:
                failed += 1
                print("  [خطا]   {}: {}".format(record["name"], exc))
        if failed:
            print("\nتعداد رکوردهای ناموفق:", failed)
            return 1
        print("\nهر سه رکورد با موفقیت به‌روزرسانی شدند.")
        return 0
    except KeyboardInterrupt:
        print("\nلغو شد.")
        return 130
    except Exception as exc:
        print("\nخطا:", exc)
        return 1

if __name__ == "__main__":
    sys.exit(main())
