# Source package contribution policy

**Maintainer: Hrithik Dhongadi**

Do not modify the packages listed below directly. If a change is needed,
contact the maintainer and have the change made through them.

## Packages changed through the maintainer

- `TriDrishti-ControllerNode`
- `TriDrishti-MyActuator-CPF`
- `TriDrishti-STMHALNode`
- `TriDrishti-TestNode`
- `attitude-correction-i2w`
- `dwe-cam-gst-i2w`
- `i2w`
- `local-ekf-i2w`
- `mip-i2w`
- `mission-planner-i2w`
- `ouster-lidar-pub`
- `robot-tf-static-i2w`
- `robot-ui-sync`
- `scan-control-i2w`
- `stm-mosfet-cli-temp`
- `tank-localization-i2w`

## Exception: `crawler-i2w-msgs`

Contributors may propose changes to `crawler-i2w-msgs` using this process:

1. Create a separate branch in the `crawler-i2w-msgs` repository.
2. Make and commit the proposed changes on that branch.
3. Submit a pull request to the repository.
4. Wait for the maintainer to review and approve the pull request before it is
   merged.

Do not commit contributor changes directly to the main branch. This exception
does not extend to the other packages under `src/`.
