mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

mock_provider "aws" {
  alias = "us_east_1"
}

variables {
  name                  = "aip-test"
  vpc_id                = "vpc-123"
  internet_gateway_id   = "igw-123"
  alb_arn               = "arn:aws:elasticloadbalancing:ap-southeast-2:123456789012:loadbalancer/app/aip-test/1"
  alb_dns_name          = "internal-aip-test.ap-southeast-2.elb.amazonaws.com"
  alb_listener_arn      = "arn:aws:elasticloadbalancing:ap-southeast-2:123456789012:listener/app/aip-test/1/2"
  alb_security_group_id = "sg-alb"
}

run "api_paths_bypass_spa_and_cache" {
  command = plan
  assert {
    condition     = [for b in aws_cloudfront_distribution.app.ordered_cache_behavior : b.path_pattern] == ["/api", "/api/*", "/.well-known/*"]
    error_message = "MCP is not routed unless expose_mcp = true"
  }
  assert {
    condition     = alltrue([for b in aws_cloudfront_distribution.app.ordered_cache_behavior : b.target_origin_id == "api-alb" && length(b.function_association) == 0 && b.compress == false && length(b.allowed_methods) == 7])
    error_message = "API behaviors: ALB origin, no SPA function, no compression (SSE), all methods"
  }
  assert {
    condition     = length(aws_cloudfront_distribution.app.default_cache_behavior[0].function_association) == 1
    error_message = "SPA rewrite only on the static default behavior"
  }
  assert {
    condition     = aws_cloudfront_cache_policy.api.max_ttl <= 1 && contains(aws_cloudfront_cache_policy.api.parameters_in_cache_key_and_forwarded_to_origin[0].headers_config[0].headers[0].items, "Authorization")
    error_message = "API policy forwards Authorization and does not cache"
  }
  assert {
    condition     = aws_cloudfront_vpc_origin.alb.vpc_origin_endpoint_config[0].origin_protocol_policy == "http-only"
    error_message = "VPC origin to the internal ALB"
  }
  assert {
    condition     = aws_wafv2_web_acl.this.scope == "CLOUDFRONT"
    error_message = "WAF scope CLOUDFRONT (us-east-1 provider)"
  }
}

run "expose_mcp" {
  command = plan
  variables {
    expose_mcp = true
  }
  assert {
    condition     = contains([for b in aws_cloudfront_distribution.app.ordered_cache_behavior : b.path_pattern], "/mcp/*") && contains([for b in aws_cloudfront_distribution.app.ordered_cache_behavior : b.path_pattern], "/mcp")
    error_message = "MCP routed when exposed"
  }
}

run "sse_timeouts" {
  command = plan
  assert {
    condition     = one([for o in aws_cloudfront_distribution.app.origin : o.vpc_origin_config[0].origin_read_timeout if o.origin_id == "api-alb"]) > 15
    error_message = "origin read timeout must exceed the 15 s SSE heartbeat"
  }
}
