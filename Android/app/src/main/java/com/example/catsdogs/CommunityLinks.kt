package com.example.catsdogs

private const val communityScheme = "catsdogs"

internal fun publicProfileLink(token: String) = "$communityScheme://profile/$token"

internal fun acceptsCommunityLink(scheme: String?) = scheme == communityScheme
