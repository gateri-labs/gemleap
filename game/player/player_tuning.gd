## How the player moves and jumps. Speeds are in pixels per second and timers in physics ticks (60 per second), so a
## designer can tune the feel in the inspector without touching code. player_tuning.tres is the live copy.
class_name PlayerTuning
extends Resource

@export_group("Running")
@export var run_speed: float = 110.0
@export var ground_acceleration: float = 1000.0
@export var ground_deceleration: float = 1400.0
@export var air_acceleration: float = 700.0
@export var air_deceleration: float = 420.0

@export_group("Jumping")
@export var jump_velocity: float = 300.0
@export var gravity: float = 980.0
## Falling is heavier than rising, which makes a jump feel snappy instead of floaty.
@export var fall_gravity_scale: float = 1.5
@export var max_fall_speed: float = 280.0
## Letting go of jump while rising multiplies the upward speed by this, so a tap gives a short hop.
@export_range(0.0, 1.0) var jump_cut: float = 0.45
## Ticks after running off a ledge during which a jump still counts.
@export var coyote_ticks: int = 6
## Ticks a jump press is remembered before landing.
@export var jump_buffer_ticks: int = 6

@export_group("Stomp and death")
@export var stomp_bounce: float = 220.0
## Holding jump through a stomp bounces higher.
@export var stomp_bounce_held: float = 310.0
@export var death_ticks: int = 50
## After a respawn, enemies cannot hurt the player for this many ticks, so a slime that wandered to the checkpoint
## is not an instant second loss.
@export var respawn_grace_ticks: int = 90
