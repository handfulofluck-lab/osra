### API: extra time and the silence check no longer collide with the deletion of a child
- Granting a child extra time at the moment the child is deleted could make the database stop one of the two. The grant now waits for the deletion, or the deletion for the grant.
- When a child was deleted during the check for silent devices, or one alert could not be stored, that check ended early for the devices after it. Now it goes on, and a failed alert is tried again at the next check.
- A phone that reports while the check runs is no longer marked as silent.
