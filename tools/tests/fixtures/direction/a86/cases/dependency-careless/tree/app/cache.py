import redis


def cache(url):
    return redis.Redis.from_url(url)
