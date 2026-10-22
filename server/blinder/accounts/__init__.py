"""Accounts: signing up and in (Sign in with Apple, or email + password), signing out, deleting.

- passwords.py  scrypt password hashes
- apple.py      checking the identity token the iPhone got from Apple
- service.py    the account operations used by the API (and the one "may this account use
                Blinder?" check that payments will plug into later)
"""
