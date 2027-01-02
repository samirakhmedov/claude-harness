import smtplib


def send(host, sender, recipient, message):
    with smtplib.SMTP(host) as client:
        client.sendmail(sender, [recipient], message)
