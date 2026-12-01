resource "aws_subnet" "private_2" {
  vpc_id            = aws_vpc.this.id
  cidr_block        = "10.0.11.0/24"
  availability_zone = "ap-south-1a"
  tags              = { Name = "${var.name}-private-2" }
}

output "private_subnet_ids" {
  value = [aws_subnet.private.id, aws_subnet.private_2.id]
}

